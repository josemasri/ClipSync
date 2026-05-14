import Foundation
import Security
import CryptoKit
import os

enum TLSIdentityError: Error {
    case keyCreation(String)
    case identityCreation(String)
    case keychain(OSStatus)
    case importFailed(String)
}

final class TLSIdentity {
    let secIdentity: SecIdentity
    let certificate: SecCertificate
    let fingerprintHex: String

    private static let log = Logger(subsystem: "com.clipsync", category: "tls")
    private static let identityLabel = "com.clipsync.identity"

    private init(secIdentity: SecIdentity, certificate: SecCertificate, fingerprintHex: String) {
        self.secIdentity = secIdentity
        self.certificate = certificate
        self.fingerprintHex = fingerprintHex
    }

    static func loadOrCreate() throws -> TLSIdentity {
        if let existing = try? load() { return existing }
        return try create()
    }

    private static func load() throws -> TLSIdentity {
        let q: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: identityLabel,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let cf = out else {
            throw TLSIdentityError.keychain(status)
        }
        let identity = cf as! SecIdentity
        var certRef: SecCertificate?
        SecIdentityCopyCertificate(identity, &certRef)
        guard let cert = certRef else {
            throw TLSIdentityError.identityCreation("no cert")
        }
        let fp = sha256Fingerprint(of: cert)
        return TLSIdentity(secIdentity: identity, certificate: cert, fingerprintHex: fp)
    }

    private static func create() throws -> TLSIdentity {
        // why: P-256 keys via Security; PKCS12 import path avoids manual DER for identity creation
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: false,
            ],
        ]
        var error: Unmanaged<CFError>?
        guard let privKey = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
            throw TLSIdentityError.keyCreation(error?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        guard let pubKey = SecKeyCopyPublicKey(privKey) else {
            throw TLSIdentityError.keyCreation("no pubkey")
        }
        guard let pubKeyData = SecKeyCopyExternalRepresentation(pubKey, &error) as Data? else {
            throw TLSIdentityError.keyCreation("pubkey rep")
        }

        let certDER = try buildSelfSignedCertificate(
            publicKeyData: pubKeyData as Data,
            privateKey: privKey,
            commonName: Host.current().localizedName ?? "ClipSync"
        )

        guard let cert = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw TLSIdentityError.identityCreation("cert from DER")
        }

        let identity = try createIdentity(privateKey: privKey, certificate: cert)
        let fp = sha256Fingerprint(of: cert)
        log.info("Created TLS identity fp=\(fp, privacy: .public)")
        return TLSIdentity(secIdentity: identity, certificate: cert, fingerprintHex: fp)
    }

    private static func createIdentity(privateKey: SecKey, certificate: SecCertificate) throws -> SecIdentity {
        // why: persist private key into default keychain with label, then add cert; query yields SecIdentity
        let keyAdd: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: privateKey,
            kSecAttrLabel as String: identityLabel,
            kSecAttrApplicationTag as String: Data(identityLabel.utf8),
        ]
        let kStatus = SecItemAdd(keyAdd as CFDictionary, nil)
        guard kStatus == errSecSuccess || kStatus == errSecDuplicateItem else {
            throw TLSIdentityError.keychain(kStatus)
        }
        let certAdd: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: identityLabel,
        ]
        let cStatus = SecItemAdd(certAdd as CFDictionary, nil)
        guard cStatus == errSecSuccess || cStatus == errSecDuplicateItem else {
            throw TLSIdentityError.keychain(cStatus)
        }

        let q: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: identityLabel,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        guard s == errSecSuccess, let cf = out else {
            throw TLSIdentityError.keychain(s)
        }
        return cf as! SecIdentity
    }

    static func sha256Fingerprint(of cert: SecCertificate) -> String {
        let data = SecCertificateCopyData(cert) as Data
        let hash = SHA256.hash(data: data)
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}
