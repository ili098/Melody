import Foundation
import zlib

/// 字节 ↔ JSON 数组文本的转换。
///
/// JS 与原生之间传 zlib 数据不能走 base64：任意字节经 UTF-8 编成
/// 字符串会变形（>127 的字节占两个 UTF-8 码元）。两端约定用
/// `[49,50,51]` 这样的字节数组 JSON 传输。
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

/// `lx.utils.zlib` 的原生实现（inflate / deflate）。
///
/// 大量**加密音源**（聆澜、玉宁熙这类）用 zlib 压缩接口响应与请求体：
/// 脚本里 `lx.utils.zlib.inflate(base64)` 一调用，引擎必须能给出原生实现，
/// 否则脚本当场抛错，表现为「这个音源用不了」。语义对齐 Node 的
/// `zlib.inflateSync` / `zlib.deflateSync`（zlib 容器格式，带 0x78 头）。
enum LxZlib {

    /// zlib 解压。缓冲从 4 倍输入起步，`Z_BUF_ERROR` 翻倍重试——
    /// `uncompress` 需要调用方预留输出空间，而压缩比可能很高。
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

    /// zlib 压缩（zlib 容器格式）。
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

    /// 解压结果包成 JSON 字节数组文本（preload 侧 JSON.parse 后包成 Uint8Array）。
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

    /// 压缩 base64 输入；`format == "base64"` 返回 base64，否则字节数组 JSON。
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
