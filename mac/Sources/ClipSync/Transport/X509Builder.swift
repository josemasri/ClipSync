import Foundation
import Security
import CryptoKit

// Minimal DER encoder + self-signed P-256 X.509 v3 certificate builder.
// why: macOS has no public API to build a SecCertificate from a SecKey directly;
// hand-rolled DER is the only no-dep path that yields a usable SecIdentity.

enum DERError: Error {
    case signFailed(String)
    case invalidPublicKey
}

enum DER {
    static func len(_ n: Int) -> Data {
        if n < 0x80 { return Data([UInt8(n)]) }
        var bytes: [UInt8] = []
        var x = n
        while x > 0 { bytes.insert(UInt8(x & 0xff), at: 0); x >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func tlv(_ tag: UInt8, _ body: Data) -> Data {
        var out = Data([tag])
        out.append(len(body.count))
        out.append(body)
        return out
    }

    static func sequence(_ body: Data) -> Data { tlv(0x30, body) }
    static func set(_ body: Data) -> Data { tlv(0x31, body) }
    static func octetString(_ body: Data) -> Data { tlv(0x04, body) }
    static func bitString(_ body: Data) -> Data {
        var v = Data([0x00])
        v.append(body)
        return tlv(0x03, v)
    }
    static func utf8String(_ s: String) -> Data { tlv(0x0c, Data(s.utf8)) }
    static func printableString(_ s: String) -> Data { tlv(0x13, Data(s.utf8)) }
    static func utcTime(_ d: Date) -> Data {
        let f = DateFormatter()
        f.dateFormat = "yyMMddHHmmss'Z'"
        f.timeZone = TimeZone(identifier: "UTC")
        return tlv(0x17, Data(f.string(from: d).utf8))
    }
    static func generalizedTime(_ d: Date) -> Data {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMddHHmmss'Z'"
        f.timeZone = TimeZone(identifier: "UTC")
        return tlv(0x18, Data(f.string(from: d).utf8))
    }
    static func integer(_ bytes: Data) -> Data {
        var b = bytes
        // Pad if high bit set (DER positive integer)
        if let first = b.first, first & 0x80 != 0 {
            b.insert(0x00, at: 0)
        }
        if b.isEmpty { b = Data([0x00]) }
        return tlv(0x02, b)
    }
    static func integer(_ value: Int) -> Data {
        if value == 0 { return tlv(0x02, Data([0x00])) }
        var v = value
        var bytes: [UInt8] = []
        while v > 0 { bytes.insert(UInt8(v & 0xff), at: 0); v >>= 8 }
        return integer(Data(bytes))
    }

    static func oid(_ s: String) -> Data {
        let parts = s.split(separator: ".").compactMap { UInt64($0) }
        var out: [UInt8] = []
        guard parts.count >= 2 else { return Data() }
        out.append(UInt8(parts[0] * 40 + parts[1]))
        for p in parts.dropFirst(2) {
            var v = p
            var stack: [UInt8] = []
            stack.append(UInt8(v & 0x7f))
            v >>= 7
            while v > 0 {
                stack.append(UInt8((v & 0x7f) | 0x80))
                v >>= 7
            }
            out.append(contentsOf: stack.reversed())
        }
        return tlv(0x06, Data(out))
    }

    static func contextSpecific(_ n: UInt8, constructed: Bool, _ body: Data) -> Data {
        let tag: UInt8 = 0xa0 | (constructed ? 0x20 : 0x00) | n
        // contextSpecific [n] EXPLICIT
        return tlv(tag & 0xbf | 0xa0, body)
    }

    static func explicit(_ n: UInt8, _ body: Data) -> Data {
        let tag: UInt8 = 0xa0 | n
        return tlv(tag, body)
    }
}

func buildSelfSignedCertificate(publicKeyData: Data, privateKey: SecKey, commonName: String) throws -> Data {
    // SPKI: SEQUENCE { AlgorithmIdentifier { ecPublicKey, prime256v1 }, BIT STRING publicKey }
    let oidECPublicKey = DER.oid("1.2.840.10045.2.1")
    let oidPrime256v1 = DER.oid("1.2.840.10045.3.1.7")
    let algSPKI = DER.sequence(oidECPublicKey + oidPrime256v1)

    // SecKey exports uncompressed point as 0x04 || X || Y (65 bytes). That's the BIT STRING value.
    let spki = DER.sequence(algSPKI + DER.bitString(publicKeyData))

    // Name: CN
    let oidCN = DER.oid("2.5.4.3")
    let cnAttr = DER.sequence(oidCN + DER.utf8String(commonName))
    let rdn = DER.set(cnAttr)
    let name = DER.sequence(rdn)

    // Validity: now-1day .. now+10years
    let notBefore = DER.utcTime(Date(timeIntervalSinceNow: -86400))
    let notAfter = DER.utcTime(Date(timeIntervalSinceNow: 86400 * 365 * 10))
    let validity = DER.sequence(notBefore + notAfter)

    // Serial: random 8 bytes (positive)
    var serialBytes = Data(count: 8)
    _ = serialBytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
    serialBytes[0] &= 0x7f
    let serial = DER.integer(serialBytes)

    // Signature alg: ecdsa-with-SHA256 (1.2.840.10045.4.3.2) — same in both tbs and outer
    let sigAlg = DER.sequence(DER.oid("1.2.840.10045.4.3.2"))

    // Version: v3 ([0] EXPLICIT INTEGER 2)
    let version = DER.explicit(0, DER.integer(2))

    // Extensions: basicConstraints CA=false, keyUsage digitalSignature+keyEncipherment, extKeyUsage serverAuth+clientAuth
    let bcExt: Data = {
        let body = DER.sequence(Data()) // empty SEQUENCE => CA=false default
        return DER.sequence(DER.oid("2.5.29.19") + DER.octetString(body))
    }()
    let kuExt: Data = {
        // BIT STRING 0xA0 (digitalSignature, keyEncipherment) – 3 unused bits
        let bs = Data([0x03, 0x02, 0x05, 0xa0])
        return DER.sequence(DER.oid("2.5.29.15") + DER.octetString(bs))
    }()
    let ekuExt: Data = {
        let serverAuth = DER.oid("1.3.6.1.5.5.7.3.1")
        let clientAuth = DER.oid("1.3.6.1.5.5.7.3.2")
        let body = DER.sequence(serverAuth + clientAuth)
        return DER.sequence(DER.oid("2.5.29.37") + DER.octetString(body))
    }()
    let extensions = DER.explicit(3, DER.sequence(bcExt + kuExt + ekuExt))

    let tbs = DER.sequence(version + serial + sigAlg + name + validity + name + spki + extensions)

    // Sign tbs with ECDSA-SHA256
    var error: Unmanaged<CFError>?
    guard let sig = SecKeyCreateSignature(
        privateKey,
        .ecdsaSignatureMessageX962SHA256,
        tbs as CFData,
        &error
    ) as Data? else {
        throw DERError.signFailed(error?.takeRetainedValue().localizedDescription ?? "unknown")
    }

    let cert = DER.sequence(tbs + sigAlg + DER.bitString(sig))
    return cert
}
