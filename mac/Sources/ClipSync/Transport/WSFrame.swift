import Foundation

enum WSOpcode: UInt8 {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA
}

struct WSFrame {
    let fin: Bool
    let opcode: WSOpcode
    let payload: Data
}

enum WSParseError: Error {
    case needMoreData
    case invalidOpcode
    case payloadTooLarge
    case unmaskedClientFrame
    case rsvBitsSet
}

enum WSFraming {
    static let maxPayload: Int = 10 * 1024 * 1024

    /// Parse a single frame from `buffer`. Returns the frame and bytes consumed, or nil if incomplete.
    static func parseFrame(_ buffer: Data) throws -> (WSFrame, Int)? {
        if buffer.count < 2 { return nil }
        let b0 = buffer[buffer.startIndex]
        let b1 = buffer[buffer.startIndex + 1]
        let fin = (b0 & 0x80) != 0
        if (b0 & 0x70) != 0 { throw WSParseError.rsvBitsSet }
        guard let opcode = WSOpcode(rawValue: b0 & 0x0F) else {
            throw WSParseError.invalidOpcode
        }
        let masked = (b1 & 0x80) != 0
        var payloadLen = Int(b1 & 0x7F)
        var idx = buffer.startIndex + 2

        if payloadLen == 126 {
            if buffer.count < 4 { return nil }
            payloadLen = Int(buffer[idx]) << 8 | Int(buffer[idx + 1])
            idx += 2
        } else if payloadLen == 127 {
            if buffer.count < 10 { return nil }
            var v: UInt64 = 0
            for i in 0..<8 { v = (v << 8) | UInt64(buffer[idx + i]) }
            idx += 8
            if v > UInt64(maxPayload) { throw WSParseError.payloadTooLarge }
            payloadLen = Int(v)
        }

        if payloadLen > maxPayload { throw WSParseError.payloadTooLarge }
        if !masked { throw WSParseError.unmaskedClientFrame }

        let neededBytes = (idx - buffer.startIndex) + 4 + payloadLen
        if buffer.count < neededBytes { return nil }

        let maskKey = [buffer[idx], buffer[idx+1], buffer[idx+2], buffer[idx+3]]
        idx += 4

        var payload = Data(count: payloadLen)
        if payloadLen > 0 {
            payload.withUnsafeMutableBytes { dst in
                let dstP = dst.bindMemory(to: UInt8.self).baseAddress!
                buffer.withUnsafeBytes { src in
                    let srcP = src.bindMemory(to: UInt8.self).baseAddress!.advanced(by: idx - buffer.startIndex)
                    for i in 0..<payloadLen {
                        dstP[i] = srcP[i] ^ maskKey[i % 4]
                    }
                }
            }
        }

        let consumed = neededBytes
        return (WSFrame(fin: fin, opcode: opcode, payload: payload), consumed)
    }

    /// Build an outgoing server frame (no masking).
    static func buildFrame(opcode: WSOpcode, payload: Data, fin: Bool = true) -> Data {
        var out = Data()
        out.append((fin ? 0x80 : 0x00) | opcode.rawValue)
        let len = payload.count
        if len < 126 {
            out.append(UInt8(len))
        } else if len <= 0xFFFF {
            out.append(126)
            out.append(UInt8((len >> 8) & 0xFF))
            out.append(UInt8(len & 0xFF))
        } else {
            out.append(127)
            var n = UInt64(len)
            var bytes = [UInt8](repeating: 0, count: 8)
            for i in (0..<8).reversed() {
                bytes[i] = UInt8(n & 0xFF)
                n >>= 8
            }
            out.append(contentsOf: bytes)
        }
        out.append(payload)
        return out
    }

    static func buildClose(code: UInt16, reason: String) -> Data {
        var body = Data()
        body.append(UInt8((code >> 8) & 0xFF))
        body.append(UInt8(code & 0xFF))
        body.append(Data(reason.utf8))
        return buildFrame(opcode: .close, payload: body)
    }
}
