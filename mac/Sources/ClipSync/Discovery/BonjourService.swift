import Foundation
import os

final class BonjourService: NSObject, NetServiceDelegate {
    private let log = Logger(subsystem: "com.clipsync", category: "bonjour")
    private var service: NetService?

    func publish(port: Int32, fingerprint: String) {
        let svc = NetService(domain: "local.", type: "_clipsync._tcp.", name: "", port: port)
        svc.delegate = self
        let txt: [String: Data] = [
            "v": Data("1".utf8),
            "fp": Data(fingerprint.utf8),
        ]
        svc.setTXTRecord(NetService.data(fromTXTRecord: txt))
        svc.schedule(in: .main, forMode: .common)
        svc.publish()
        self.service = svc
        log.info("Bonjour publishing _clipsync._tcp on port \(port, privacy: .public)")
    }

    func stop() {
        service?.stop()
        service = nil
    }

    func netServiceDidPublish(_ sender: NetService) {
        log.info("Bonjour published: \(sender.name, privacy: .public)")
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String : NSNumber]) {
        log.error("Bonjour failed: \(errorDict, privacy: .public)")
    }
}
