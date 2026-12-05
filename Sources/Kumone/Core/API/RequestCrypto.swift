import Foundation
import CommonCrypto
import CryptoKit

/// Request encryption (eapi): AES-128-ECB over
/// "url + payload + md5 digest" with a fixed key, hex output.
enum RequestCrypto {
    private static let eapiKey = "e82ckenh8dichen8"

    /// Encrypts a JSON payload for an `/eapi/...` endpoint.
    /// - Parameter apiPath: the internal API path, e.g. "/api/song/enhance/player/url/v1"
    static func eapi(apiPath: String, payload: Data) -> [String: String] {
        let text = String(decoding: payload, as: UTF8.self)
        let message = "nobody\(apiPath)use\(text)md5forencrypt"
        let digest = Insecure.MD5.hash(data: Data(message.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let data = "\(apiPath)-36cd479b6b5-\(text)-36cd479b6b5-\(digest)"
        let encrypted = aes128(Data(data.utf8), key: eapiKey)
        return ["params": encrypted.map { String(format: "%02X", $0) }.joined()]
    }

    /// AES-128-ECB encryption with PKCS7 padding.
    private static func aes128(_ data: Data, key: String) -> Data {
        let keyData = Data(key.utf8)
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var written = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { dataPtr in
                keyData.withUnsafeBytes { keyPtr in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
                            keyPtr.baseAddress, keyData.count, nil,
                            dataPtr.baseAddress, data.count,
                            outPtr.baseAddress, outPtr.count, &written)
                }
            }
        }
        precondition(status == kCCSuccess, "AES encryption failed: \(status)")
        return out.prefix(written)
    }

    // MARK: - weapi

    /// weapi 的固定盐、会话密钥与 IV。会话密钥取 16 字节常量，
    /// `encSecKey` 是对应 RSA(反转后的密钥) 的常量结果，省掉运行时 RSA。
    /// 这些是网易云网页端公开的协议参数，不含账号信息。
    private static let weapiIV = Data("0102030405060708".utf8)
    private static let weapiPresetKey = Data("0CoJUm6Qyw8W8jud".utf8)
    private static let weapiSecretKey = Data("kumone-weapi-key".utf8)
    private static let weapiEncSecKey =
        "ac585744a726a4179496ba336d27e47d78f4b06fbc2adfa013f60d052c95ec59"
        + "f693b30643dc30a860afc3773bf195103e105b7f0845a4aa068dea3224d8bd65"
        + "17e4c39e41592bcbe8ce8e9869173465694e77ff6337efd1f519fba5a73033f7"
        + "63a9dc8b0ab68717404958681812d520782250c000ee488307275ba8ed5f7e1a"

    /// Encrypts a JSON payload for a `/weapi/...` endpoint: AES-CBC once with
    /// the public salt, once with the session key, both base64.
    static func weapi(_ payload: Data) -> [String: String] {
        let first = aesCBC(payload, key: weapiPresetKey).base64EncodedString()
        let second = aesCBC(Data(first.utf8), key: weapiSecretKey).base64EncodedString()
        return ["params": second, "encSecKey": weapiEncSecKey]
    }

    /// AES-128-CBC encryption with PKCS7 padding.
    private static func aesCBC(_ data: Data, key: Data) -> Data {
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var written = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { dataPtr in
                key.withUnsafeBytes { keyPtr in
                    weapiIV.withUnsafeBytes { ivPtr in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                                dataPtr.baseAddress, data.count,
                                outPtr.baseAddress, outPtr.count, &written)
                    }
                }
            }
        }
        precondition(status == kCCSuccess, "AES-CBC encryption failed: \(status)")
        return out.prefix(written)
    }
}
