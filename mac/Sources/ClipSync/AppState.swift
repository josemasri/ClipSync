import Foundation
import Combine
import AppKit
import os

@MainActor
final class AppState: ObservableObject {
    enum Status: Equatable {
        case starting
        case listening(port: UInt16)
        case connected(peer: String)
        case error(String)
    }

    @Published var status: Status = .starting
    @Published var peerName: String? = nil
    @Published var fingerprintHex: String = ""
    @Published var port: UInt16 = 0
    @Published var pairingURL: URL? = nil

    private let log = Logger(subsystem: "com.clipsync", category: "state")
    private var tls: TLSIdentity?
    private var server: WebSocketServer?
    private var bonjour: BonjourService?
    private var watcher: PasteboardWatcher?
    private let loopRing = LoopPreventionRing()
    private var psk: Data = Data()

    let deviceName: String = Host.current().localizedName ?? "Mac"

    func start() {
        do {
            let tls = try TLSIdentity.loadOrCreate()
            self.tls = tls
            self.fingerprintHex = tls.fingerprintHex

            self.psk = PSKAuth.loadOrCreatePSK()

            let watcher = PasteboardWatcher(ring: loopRing)
            self.watcher = watcher

            let server = WebSocketServer(
                identity: tls,
                psk: psk,
                deviceName: deviceName,
                ring: loopRing,
                watcher: watcher
            )
            server.onStatus = { [weak self] s in
                Task { @MainActor in self?.applyServerStatus(s) }
            }
            self.server = server

            let boundPort = try server.start()
            self.port = boundPort
            self.status = .listening(port: boundPort)

            let bonjour = BonjourService()
            bonjour.publish(port: Int32(boundPort), fingerprint: tls.fingerprintHex)
            self.bonjour = bonjour

            watcher.start { [weak self] payload in
                self?.server?.broadcast(payload)
            }

            self.pairingURL = buildPairingURL()
            log.info("Started; port=\(boundPort, privacy: .public) fp=\(tls.fingerprintHex, privacy: .public)")
        } catch {
            log.error("Start failed: \(String(describing: error), privacy: .public)")
            self.status = .error("\(error)")
        }
    }

    func stop() {
        watcher?.stop()
        server?.stop()
        bonjour?.stop()
    }

    func resetPairing() {
        PSKAuth.deletePSK()
        self.psk = PSKAuth.loadOrCreatePSK()
        server?.updatePSK(psk)
        self.peerName = nil
        self.pairingURL = buildPairingURL()
    }

    private func applyServerStatus(_ s: WebSocketServer.ServerStatus) {
        switch s {
        case .listening(let p):
            self.status = .listening(port: p)
            self.peerName = nil
        case .connected(let name):
            self.status = .connected(peer: name)
            self.peerName = name
        case .disconnected:
            if case .listening(let p) = self.status {
                self.status = .listening(port: p)
            } else {
                self.status = .listening(port: self.port)
            }
            self.peerName = nil
        }
    }

    private func buildPairingURL() -> URL? {
        guard !fingerprintHex.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = "clipsync"
        comps.host = "pair"
        let host = bonjourHostName()
        let pskB64u = Base64URL.encode(psk)
        comps.queryItems = [
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "fp", value: fingerprintHex),
            URLQueryItem(name: "psk", value: pskB64u),
            URLQueryItem(name: "name", value: deviceName),
        ]
        return comps.url
    }

    private func bonjourHostName() -> String {
        // why: prefer .local hostname so Android resolves via mDNS regardless of IP changes
        let n = ProcessInfo.processInfo.hostName
        if n.hasSuffix(".local") { return n }
        return n + ".local"
    }
}
