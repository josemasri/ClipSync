import Foundation
import AppKit
import CryptoKit
import os

struct ClipboardPayload {
    enum Kind { case text, image }
    let kind: Kind
    let data: Data
    let hash: String
}

final class LoopPreventionRing {
    private var hashes: [String] = []
    private let lock = NSLock()
    private let capacity = 8

    func contains(_ h: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return hashes.contains(h)
    }

    func push(_ h: String) {
        lock.lock(); defer { lock.unlock() }
        hashes.append(h)
        if hashes.count > capacity { hashes.removeFirst(hashes.count - capacity) }
    }
}

final class PasteboardWatcher {
    private let pb = NSPasteboard.general
    private var lastChange: Int = -1
    private var timer: Timer?
    private let ring: LoopPreventionRing
    private let log = Logger(subsystem: "com.clipsync", category: "pb")
    private var onChange: ((ClipboardPayload) -> Void)?

    init(ring: LoopPreventionRing) { self.ring = ring }

    func start(onChange: @escaping (ClipboardPayload) -> Void) {
        self.onChange = onChange
        self.lastChange = pb.changeCount
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        let cc = pb.changeCount
        if cc == lastChange { return }
        lastChange = cc
        guard let payload = readPasteboard() else { return }
        if ring.contains(payload.hash) {
            log.info("Skip rebound clipboard \(payload.hash.prefix(8), privacy: .public)")
            return
        }
        onChange?(payload)
    }

    private func readPasteboard() -> ClipboardPayload? {
        if let s = pb.string(forType: .string) {
            let d = Data(s.utf8)
            return ClipboardPayload(kind: .text, data: d, hash: sha256Hex(d))
        }
        if let png = pb.data(forType: .png) {
            return ClipboardPayload(kind: .image, data: png, hash: sha256Hex(png))
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return ClipboardPayload(kind: .image, data: png, hash: sha256Hex(png))
        }
        return nil
    }

    func applyRemote(_ payload: ClipboardPayload) {
        ring.push(payload.hash)
        DispatchQueue.main.async {
            self.pb.clearContents()
            switch payload.kind {
            case .text:
                if let s = String(data: payload.data, encoding: .utf8) {
                    self.pb.setString(s, forType: .string)
                }
            case .image:
                self.pb.setData(payload.data, forType: .png)
            }
            self.lastChange = self.pb.changeCount
            self.log.info("Applied remote \(payload.kind == .text ? "text" : "image", privacy: .public) \(payload.data.count, privacy: .public)b")
        }
    }

    private func sha256Hex(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }
}
