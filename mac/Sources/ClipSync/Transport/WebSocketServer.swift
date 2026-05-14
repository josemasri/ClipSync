import Foundation
import Network
import CryptoKit
import os

final class WebSocketServer: @unchecked Sendable {
    enum ServerStatus {
        case listening(port: UInt16)
        case connected(peer: String)
        case disconnected
    }

    private let log = Logger(subsystem: "com.clipsync", category: "ws")
    private let identity: TLSIdentity
    private var psk: Data
    private let deviceName: String
    private let ring: LoopPreventionRing
    private weak var watcher: PasteboardWatcher?

    var onStatus: ((ServerStatus) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.clipsync.ws.listener")
    private var current: Connection?
    private let connLock = NSLock()

    init(identity: TLSIdentity, psk: Data, deviceName: String, ring: LoopPreventionRing, watcher: PasteboardWatcher) {
        self.identity = identity
        self.psk = psk
        self.deviceName = deviceName
        self.ring = ring
        self.watcher = watcher
    }

    func updatePSK(_ data: Data) { self.psk = data }

    func start() throws -> UInt16 {
        let options = NWProtocolTLS.Options()
        let sec = options.securityProtocolOptions
        // why: pass our SecIdentity so NWListener uses our self-signed cert for TLS
        let secIdentity = sec_identity_create(identity.secIdentity)!
        sec_protocol_options_set_local_identity(sec, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv13)

        let params = NWParameters(tls: options, tcp: .init())
        params.allowLocalEndpointReuse = true

        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] nwc in
            self?.acceptConnection(nwc)
        }
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let p = listener.port?.rawValue {
                    self?.log.info("WS listening on \(p, privacy: .public)")
                    self?.onStatus?(.listening(port: p))
                }
            case .failed(let err):
                self?.log.error("Listener failed: \(String(describing: err), privacy: .public)")
            default: break
            }
        }
        listener.start(queue: queue)
        self.listener = listener

        // Wait briefly for port to bind
        for _ in 0..<50 {
            if let p = listener.port?.rawValue { return p }
            usleep(20_000)
        }
        return listener.port?.rawValue ?? 0
    }

    func stop() {
        listener?.cancel()
        listener = nil
        connLock.lock()
        current?.close(code: 1000, reason: "shutdown")
        current = nil
        connLock.unlock()
    }

    func broadcast(_ payload: ClipboardPayload) {
        connLock.lock()
        let c = current
        connLock.unlock()
        c?.sendClipboard(payload)
    }

    private func acceptConnection(_ nwc: NWConnection) {
        connLock.lock()
        if let old = current {
            log.info("Replacing existing connection")
            old.close(code: 1000, reason: "replaced")
        }
        let conn = Connection(
            nwConn: nwc,
            psk: psk,
            deviceName: deviceName,
            ring: ring,
            log: log,
            onClose: { [weak self] in
                self?.connLock.lock()
                self?.current = nil
                self?.connLock.unlock()
                self?.onStatus?(.disconnected)
            },
            onAuthenticated: { [weak self] peer in
                self?.onStatus?(.connected(peer: peer))
            },
            onClipboard: { [weak self] payload in
                self?.watcher?.applyRemote(payload)
            }
        )
        current = conn
        connLock.unlock()
        conn.start()
    }
}

// MARK: - Per-connection actor-like class

final class Connection: @unchecked Sendable {
    private enum Phase {
        case handshakeHTTP
        case handshakeAuth
        case open
        case closed
    }

    private let nw: NWConnection
    private let psk: Data
    private let deviceName: String
    private let ring: LoopPreventionRing
    private let log: Logger
    private let onClose: () -> Void
    private let onAuthenticated: (String) -> Void
    private let onClipboard: (ClipboardPayload) -> Void

    private var phase: Phase = .handshakeHTTP
    private var rxBuffer = Data()
    private var nonceForAuth: Data?
    private let queue = DispatchQueue(label: "com.clipsync.ws.conn")
    private var keepalive: DispatchSourceTimer?
    private var lastPong = Date()

    init(nwConn: NWConnection,
         psk: Data,
         deviceName: String,
         ring: LoopPreventionRing,
         log: Logger,
         onClose: @escaping () -> Void,
         onAuthenticated: @escaping (String) -> Void,
         onClipboard: @escaping (ClipboardPayload) -> Void) {
        self.nw = nwConn
        self.psk = psk
        self.deviceName = deviceName
        self.ring = ring
        self.log = log
        self.onClose = onClose
        self.onAuthenticated = onAuthenticated
        self.onClipboard = onClipboard
    }

    func start() {
        nw.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.log.info("TLS connection ready")
                self?.receive()
            case .failed(let err):
                self?.log.error("Conn failed: \(String(describing: err), privacy: .public)")
                self?.shutdown()
            case .cancelled:
                self?.shutdown()
            default: break
            }
        }
        nw.start(queue: queue)
    }

    private func receive() {
        nw.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error = error {
                self.log.error("Receive error: \(String(describing: error), privacy: .public)")
                self.shutdown()
                return
            }
            if let data = data, !data.isEmpty {
                self.rxBuffer.append(data)
                do {
                    try self.processBuffer()
                } catch {
                    self.log.error("Process error: \(String(describing: error), privacy: .public)")
                    self.closeWith(code: 4400, reason: "malformed")
                    return
                }
            }
            if isComplete {
                self.shutdown()
                return
            }
            if self.phase != .closed { self.receive() }
        }
    }

    private func processBuffer() throws {
        switch phase {
        case .handshakeHTTP:
            try processHTTPUpgrade()
            if phase == .closed { return }
            if phase == .handshakeAuth { try processFrames() }
        case .handshakeAuth, .open:
            try processFrames()
        case .closed:
            break
        }
    }

    private func processHTTPUpgrade() throws {
        guard let endRange = rxBuffer.range(of: Data("\r\n\r\n".utf8)) else { return }
        let headerData = rxBuffer.subdata(in: rxBuffer.startIndex..<endRange.upperBound)
        rxBuffer.removeSubrange(rxBuffer.startIndex..<endRange.upperBound)

        guard let headerStr = String(data: headerData, encoding: .utf8) else {
            throw WSParseError.invalidOpcode
        }
        let lines = headerStr.split(separator: "\r\n", omittingEmptySubsequences: false).map(String.init)
        guard let requestLine = lines.first, requestLine.hasPrefix("GET ") else {
            sendHTTPError(400, "Bad Request"); shutdown(); return
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let i = line.firstIndex(of: ":") {
                let k = line[..<i].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        guard headers["upgrade"]?.lowercased() == "websocket",
              headers["connection"]?.lowercased().contains("upgrade") == true,
              let key = headers["sec-websocket-key"] else {
            sendHTTPError(400, "Bad Request"); shutdown(); return
        }
        let accept = computeWSAccept(key: key)
        let response = """
        HTTP/1.1 101 Switching Protocols\r
        Upgrade: websocket\r
        Connection: Upgrade\r
        Sec-WebSocket-Accept: \(accept)\r
        \r

        """
        send(Data(response.utf8))
        phase = .handshakeAuth
        sendServerHello()
    }

    private func sendHTTPError(_ code: Int, _ reason: String) {
        let body = "\(code) \(reason)"
        let resp = "HTTP/1.1 \(code) \(reason)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        send(Data(resp.utf8))
    }

    private func computeWSAccept(key: String) -> String {
        let magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let combined = key + magic
        let digest = Insecure.SHA1.hash(data: Data(combined.utf8))
        return Data(digest).base64EncodedString()
    }

    private func sendServerHello() {
        var nonce = Data(count: 16)
        _ = nonce.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        self.nonceForAuth = nonce
        let hello: [String: Any] = [
            "v": 1,
            "nonce": Base64URL.encode(nonce),
            "name": deviceName,
        ]
        let data = try! JSONSerialization.data(withJSONObject: hello)
        sendBinary(data)
    }

    private func processFrames() throws {
        while !rxBuffer.isEmpty {
            guard let (frame, consumed) = try WSFraming.parseFrame(rxBuffer) else { return }
            rxBuffer.removeSubrange(rxBuffer.startIndex..<(rxBuffer.startIndex + consumed))
            try handleFrame(frame)
            if phase == .closed { return }
        }
    }

    private func handleFrame(_ frame: WSFrame) throws {
        switch frame.opcode {
        case .ping:
            send(WSFraming.buildFrame(opcode: .pong, payload: frame.payload))
        case .pong:
            lastPong = Date()
        case .close:
            log.info("Peer close received")
            phase = .closed
            nw.cancel()
        case .binary:
            try handleBinary(frame.payload)
        case .text:
            log.info("Ignoring text frame")
        case .continuation:
            log.info("Ignoring continuation frame (fragmentation not supported)")
        }
    }

    private func handleBinary(_ data: Data) throws {
        log.info("rx binary \(data.count, privacy: .public) bytes phase=\(String(describing: self.phase), privacy: .public)")
        switch phase {
        case .handshakeAuth:
            try verifyAuth(data)
        case .open:
            try parseClipboardFrame(data)
        default:
            break
        }
    }

    private func verifyAuth(_ data: Data) throws {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let macB64u = obj["mac"] as? String,
              let mac = Base64URL.decode(macB64u),
              let nonce = self.nonceForAuth else {
            closeWith(code: 4401, reason: "auth"); return
        }
        let peerName = (obj["name"] as? String) ?? "peer"
        let expected = PSKAuth.hmac(key: psk, message: nonce)
        guard PSKAuth.constantTimeEqual(expected, mac) else {
            log.error("HMAC mismatch")
            closeWith(code: 4401, reason: "auth"); return
        }
        let ok: [String: Any] = ["v": 1, "ok": true]
        let okData = try JSONSerialization.data(withJSONObject: ok)
        sendBinary(okData)
        phase = .open
        onAuthenticated(peerName)
        startKeepalive()
    }

    private func parseClipboardFrame(_ data: Data) throws {
        guard let nl = data.firstIndex(of: 0x0A) else {
            closeWith(code: 4400, reason: "no-newline"); return
        }
        let headerData = data[data.startIndex..<nl]
        let payload = data[(nl + 1)...]
        guard let header = try JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let type = header["type"] as? String,
              let size = header["size"] as? Int,
              let hash = header["hash"] as? String else {
            closeWith(code: 4400, reason: "bad-header"); return
        }
        if payload.count != size {
            closeWith(code: 4400, reason: "size-mismatch"); return
        }
        if size > WSFraming.maxPayload {
            closeWith(code: 4413, reason: "too-large"); return
        }
        let kind: ClipboardPayload.Kind
        switch type {
        case "text": kind = .text
        case "image": kind = .image
        default: closeWith(code: 4400, reason: "bad-type"); return
        }
        let cp = ClipboardPayload(kind: kind, data: Data(payload), hash: hash)
        onClipboard(cp)
    }

    func sendClipboard(_ payload: ClipboardPayload) {
        let header: [String: Any] = [
            "id": UUID().uuidString.lowercased(),
            "type": payload.kind == .text ? "text" : "image",
            "mime": payload.kind == .text ? "text/plain;charset=utf-8" : "image/png",
            "size": payload.data.count,
            "ts": Int(Date().timeIntervalSince1970 * 1000),
            "origin": "mac",
            "hash": payload.hash,
        ]
        guard let headerData = try? JSONSerialization.data(withJSONObject: header) else { return }
        var msg = Data()
        msg.append(headerData)
        msg.append(0x0A)
        msg.append(payload.data)
        sendBinary(msg)
    }

    private func sendBinary(_ data: Data) {
        let frame = WSFraming.buildFrame(opcode: .binary, payload: data)
        log.info("tx binary \(data.count, privacy: .public) bytes")
        send(frame)
    }

    private func send(_ data: Data) {
        nw.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error = error {
                self?.log.error("Send error: \(String(describing: error), privacy: .public)")
            }
        })
    }

    private func startKeepalive() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 20, repeating: 20)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(self.lastPong) > 30 {
                self.log.info("Keepalive timeout")
                self.closeWith(code: 1000, reason: "timeout")
                return
            }
            self.send(WSFraming.buildFrame(opcode: .ping, payload: Data()))
        }
        timer.resume()
        self.keepalive = timer
    }

    private func closeWith(code: UInt16, reason: String) {
        send(WSFraming.buildClose(code: code, reason: reason))
        phase = .closed
        nw.cancel()
    }

    func close(code: UInt16, reason: String) {
        queue.async { [weak self] in self?.closeWith(code: code, reason: reason) }
    }

    private func shutdown() {
        if phase == .closed { return }
        phase = .closed
        keepalive?.cancel()
        keepalive = nil
        nw.cancel()
        onClose()
    }
}
