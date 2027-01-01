import Foundation
import zlib

///
enum LxJSONBytes {
    static func decode(_ text: String) -> Data? {
        guard let list = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [NSNumber]
        else { return nil }
        return Data(list.map { $0.uint8Value })
    }

    static func encode(_ data: Data) -> String {
        let list = data.map { NSNumber(value: Int($0)) }
        guard let json = try? JSONSerialization.data(withJSONObject: list),
              let text = String(data: json, encoding: .utf8)
        else { return "[]" }
        return text
    }
}

///
enum LxZlib {

    static func inflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var capacity = max(data.count * 4, 64 * 1024)
        for _ in 0..<8 {
            var out = Data(count: capacity)
            var outLength = uLongf(capacity)
            let status = out.withUnsafeMutableBytes { dstRaw -> Int32 in
                guard let dst = dstRaw.baseAddress else { return Z_STREAM_ERROR }
                return data.withUnsafeBytes { srcRaw -> Int32 in
                    guard let src = srcRaw.baseAddress else { return Z_STREAM_ERROR }
                    return uncompress(
                        dst.assumingMemoryBound(to: Bytef.self),
                        &outLength,
                        src.assumingMemoryBound(to: Bytef.self),
                        uLong(data.count))
                }
            }
            switch status {
            case Z_OK:
                out.removeSubrange(Int(outLength)..<out.count)
                return out
            case Z_BUF_ERROR:
                capacity *= 4
                continue
            default:
                return nil
            }
        }
        return nil
    }

    static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        let bound = compressBound(uLong(data.count))
        var out = Data(count: Int(bound))
        var outLength = uLongf(bound)
        let status = out.withUnsafeMutableBytes { dstRaw -> Int32 in
            guard let dst = dstRaw.baseAddress else { return Z_STREAM_ERROR }
            return data.withUnsafeBytes { srcRaw -> Int32 in
                guard let src = srcRaw.baseAddress else { return Z_STREAM_ERROR }
                return compress(
                    dst.assumingMemoryBound(to: Bytef.self),
                    &outLength,
                    src.assumingMemoryBound(to: Bytef.self),
                    uLong(data.count))
            }
        }
        guard status == Z_OK else { return nil }
        out.removeSubrange(Int(outLength)..<out.count)
        return out
    }

    static func inflateToJSON(_ payload: String) -> String {
        guard let compressed = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
              let plain = inflate(compressed)
        else { return "[]" }
        let list = plain.map { NSNumber(value: Int($0)) }
        guard let json = try? JSONSerialization.data(withJSONObject: list),
              let text = String(data: json, encoding: .utf8)
        else { return "[]" }
        return text
    }

    static func deflateFromBase64(_ payload: String, format: String) -> String {
        guard let raw = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
              let compressed = deflate(raw)
        else { return format == "base64" ? "" : "[]" }
        if format == "base64" { return compressed.base64EncodedString() }
        let list = compressed.map { NSNumber(value: Int($0)) }
        guard let json = try? JSONSerialization.data(withJSONObject: list),
              let text = String(data: json, encoding: .utf8)
        else { return "[]" }
        return text
    }
}
