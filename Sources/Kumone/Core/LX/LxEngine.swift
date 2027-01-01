import Foundation
import JavaScriptCore
import CryptoKit
import CommonCrypto
import Security

///
///
///   `init` / `request` / `cancelRequest` / `response`；
///
final class LxEngine {
    let script: LxScript
    var onUpdateAlert: ((_ scriptID: String, _ scriptName: String,
                         _ log: String, _ updateURL: String?) -> Void)?

    private let context: JSContext
    private let stateQueue = DispatchQueue(label: "well.melody.lx.engine", qos: .userInitiated)
    private let scriptKey = UUID().uuidString

    private var sources: [String: LxSourceInfo] = [:]
    private var lastException: String?
    private var lastConsoleMessage: String?
    private var earlyInited: [LxSourceInfo]?

    private var initContinuation: CheckedContinuation<[LxSourceInfo], Error>?
    private var pending: [String: CheckedContinuation<String, Error>] = [:]
    private var httpTasks: [String: URLSessionDataTask] = [:]
    private var timers: [Double: DispatchWorkItem] = [:]
    private var requestSeq = 0

    //
    private var pumping = false
    private var lastActivity = Date()

    init(script: LxScript) throws {
        guard let context = JSContext() else { throw LxError.runtimeUnavailable }
        self.script = script
        self.context = context

        context.exceptionHandler = { [weak self] _, exception in
            let text = exception?.toString() ?? "unknown"
            print("[LX] JS 异常: \(text)")
            self?.stateQueue.async { [weak self] in
                self?.lastException = text
            }
        }
    }


    ///
    func load(timeout: TimeInterval = 15) async throws -> [LxSourceInfo] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateQueue.async { [self] in
                do {
                    lastException = nil
                    lastConsoleMessage = nil
                    earlyInited = nil

                    installRuntime()

                    _ = context.evaluateScript(
                        LxPreload.script,
                        withSourceURL: URL(fileURLWithPath: "lx-preload.js")
                    )
                    try throwIfFailed("preload 执行失败")

                    guard let setup = context.objectForKeyedSubscript("lx_setup"), setup.isObject else {
                        throw LxError.runtimeUnavailable
                    }
                    _ = setup.call(withArguments: [
                        scriptKey,
                        script.id,
                        script.name,
                        script.desc,
                        script.version,
                        script.author,
                        "",
                        script.raw,
                    ])
                    try throwIfFailed("脚本环境初始化失败")

                    _ = context.evaluateScript(
                        script.raw,
                        withSourceURL: URL(fileURLWithPath: "\(script.name).js")
                    )
                    try throwIfFailed("脚本执行失败")

                    startPumpingIfNeededLocked()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        let list = try await waitInited(timeout: timeout)
        guard !list.isEmpty else { throw LxError.noSource }
        var grouped: [String: LxSourceInfo] = [:]
        for info in list { grouped[info.platform] = info }
        sources = grouped
        return list
    }

    private func throwIfFailed(_ stage: String) throws {
        if let lastException {
            throw LxError.scriptLoadFailed(Self.cleanException(lastException))
        }
        if let exception = context.exception {
            context.exception = nil
            throw LxError.scriptLoadFailed(Self.cleanException(exception.toString() ?? stage))
        }
    }

    private static func cleanException(_ text: String) -> String {
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? text
        if firstLine.hasPrefix("Error: ") {
            return String(firstLine.dropFirst("Error: ".count))
        }
        return firstLine
    }

    func supports(_ platform: String) -> Bool {
        guard let info = sources[platform] else { return false }
        return info.supportsMusicURL
    }

    func qualities(for platform: String) -> [String] {
        sources[platform]?.qualities ?? []
    }


    func musicURL(platform: String, info: [String: Any], quality: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            stateQueue.async { [self] in
                requestSeq += 1
                let requestKey = "request__\(requestSeq)_\(Int.random(in: 1000...9999))"

                let data: [String: Any] = [
                    "source": platform,
                    "action": "musicUrl",
                    "info": [
                        "type": quality,
                        "quality": quality,
                        "musicInfo": info,
                    ],
                ]

                pending[requestKey] = continuation
                startPumpingIfNeededLocked()
                callNativeLocked("request", payload: [
                    "requestKey": requestKey,
                    "data": data,
                ])
                stateQueue.asyncAfter(deadline: .now() + 20) { [weak self] in
                    guard let self, let cont = self.pending.removeValue(forKey: requestKey) else { return }
                    cont.resume(throwing: LxError.noURL("请求超时"))
                }
            }
        }
    }


    private func startPumpingIfNeededLocked() {
        touchLocked()
        guard !pumping else { return }
        pumping = true
        pumpTickLocked()
    }

    private func pumpTickLocked() {
        guard pumping else { return }
        stateQueue.asyncAfter(deadline: .now() + .milliseconds(60)) { [weak self] in
            self?.pumpOnceLocked()
        }
    }

    private func pumpOnceLocked() {
        guard pumping else { return }
        let busy = initContinuation != nil || !pending.isEmpty
            || !httpTasks.isEmpty || !timers.isEmpty
        if !busy && Date().timeIntervalSince(lastActivity) > 2 {
            pumping = false
            return
        }
        _ = context.evaluateScript("void 0")
        pumpTickLocked()
    }

    private func touchLocked() {
        lastActivity = Date()
    }


    private func installRuntime() {
        guard let global = context.globalObject else { return }
        for name in ["globalThis", "window", "self", "global"] {
            context.setObject(global, forKeyedSubscript: name as NSString)
        }

        let console: @convention(block) (String) -> Void = { [weak self] text in
            guard let self else { return }
            self.lastConsoleMessage = text
            print("[LX:\(self.script.name)] \(text)")
        }
        context.setObject(console, forKeyedSubscript: "__lxConsole__" as NSString)
        _ = context.evaluateScript(
            """
            (function () {
              var emit = function () {
                var parts = [];
                for (var i = 0; i < arguments.length; i++) parts.push(String(arguments[i]));
                __lxConsole__(parts.join(' '));
              };
              globalThis.console = {
                log: emit, info: emit, warn: emit, error: emit, debug: emit
              };
            })();
            """
        )

        installNativeCalls()
        installUtils()
    }

    private func installNativeCalls() {
        let nativeCall: @convention(block) (String?, String?, String?) -> Void = { [weak self] key, action, data in
            guard let self, let key, key == self.scriptKey else { return }
            self.handleNativeCall(key: key, action: action ?? "", data: data)
        }
        context.setObject(nativeCall, forKeyedSubscript: "__lx_native_call__" as NSString)

        let setTimer: @convention(block) (NSNumber, NSNumber) -> Void = { [weak self] identifier, milliseconds in
            guard let self else { return }
            let id = identifier.doubleValue
            let ms = max(milliseconds.doubleValue, 0)
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.timers.removeValue(forKey: id)
                self.callNativeLocked("__set_timeout__", payload: String(Int(id)))
            }
            self.timers[id] = work
            self.stateQueue.asyncAfter(deadline: .now() + ms / 1000.0, execute: work)
        }
        context.setObject(setTimer, forKeyedSubscript: "__lx_native_call__set_timeout" as NSString)
    }

    private func installUtils() {
        let str2b64: @convention(block) (String) -> String = { input in
            Data(input.utf8).base64EncodedString()
        }
        context.setObject(str2b64, forKeyedSubscript: "__lx_native_call__utils_str2b64" as NSString)

        let b642buf: @convention(block) (String) -> String = { input in
            let data = Data(base64Encoded: input, options: .ignoreUnknownCharacters) ?? Data()
            guard let json = try? JSONSerialization.data(withJSONObject: [UInt8](data)),
                  let text = String(data: json, encoding: .utf8)
            else { return "[]" }
            return text
        }
        context.setObject(b642buf, forKeyedSubscript: "__lx_native_call__utils_b642buf" as NSString)

        let str2md5: @convention(block) (String) -> String = { input in
            let decoded = input.removingPercentEncoding ?? input
            return Insecure.MD5.hash(data: Data(decoded.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
        }
        context.setObject(str2md5, forKeyedSubscript: "__lx_native_call__utils_str2md5" as NSString)

        let aes: @convention(block) (String, String, String, String) -> String = { text, key, iv, mode in
            LxCrypto.perform(op: "enc", dataB64: text, keyB64: key, ivB64: iv, mode: mode)
        }
        context.setObject(aes, forKeyedSubscript: "__lx_native_call__utils_aes_encrypt" as NSString)

        let rsa: @convention(block) (String, String, String) -> String = { text, key, padding in
            LxCrypto.rsaEncrypt(dataB64: text, publicKeyPEM: key, padding: padding)
        }
        context.setObject(rsa, forKeyedSubscript: "__lx_native_call__utils_rsa_encrypt" as NSString)

        let inflate: @convention(block) (String, String) -> String = { payload, _ in
            guard let data = LxJSONBytes.decode(payload) else { return "[]" }
            return LxJSONBytes.encode(LxZlib.inflate(data) ?? Data())
        }
        context.setObject(inflate, forKeyedSubscript: "__lx_native_call__utils_inflate" as NSString)

        let deflate: @convention(block) (String, String) -> String = { payload, _ in
            guard let data = LxJSONBytes.decode(payload) else { return "[]" }
            return LxJSONBytes.encode(LxZlib.deflate(data) ?? Data())
        }
        context.setObject(deflate, forKeyedSubscript: "__lx_native_call__utils_deflate" as NSString)
    }

    private func callNativeLocked(_ action: String, payload: Any?) {
        guard let fn = context.objectForKeyedSubscript("__lx_native__"), !fn.isUndefined else { return }
        var arguments: [Any] = [scriptKey, action]
        if let payload {
            if let text = payload as? String {
                arguments.append(text)
            } else if let number = payload as? Int {
                arguments.append(String(number))
            } else if let data = try? JSONSerialization.data(withJSONObject: payload),
                      let text = String(data: data, encoding: .utf8) {
                arguments.append(text)
            }
        }
        fn.call(withArguments: arguments)
        _ = context.evaluateScript("void 0")
    }

    private func handleNativeCall(key: String, action: String, data: String?) {
        guard key == scriptKey else { return }
        touchLocked()
        let object = data.flatMap(Self.jsonObject) ?? [:]

        switch action {
        case "init":
            handleInit(object)
        case "request":
            guard let requestKey = object["requestKey"] as? String,
                  let url = object["url"] as? String
            else { return }
            let options = object["options"] as? [String: Any] ?? [:]
            startHTTP(requestKey: requestKey, url: url, options: options)
        case "cancelRequest":
            if let requestKey = (object["requestKey"] as? String) ?? data {
                httpTasks.removeValue(forKey: requestKey)?.cancel()
                httpTasks.removeValue(forKey: requestKey)
                deliverResponse(requestKey: requestKey, error: "canceled", response: nil)
            }
        case "response":
            handleScriptResponse(object)
        case "showUpdateAlert":
            let log = object["log"] as? String ?? ""
            let updateURL = object["updateUrl"] as? String
            onUpdateAlert?(script.id, script.name, log, updateURL)
        default:
            break
        }
    }

    private func handleInit(_ object: [String: Any]) {
        guard object["status"] as? Bool == true else {
            let message = object["errorMessage"] as? String ?? "脚本初始化失败"
            finishInit(.failure(LxError.scriptLoadFailed(message)))
            return
        }
        guard let info = object["info"] as? [String: Any],
              let rawSources = info["sources"] as? [String: Any]
        else {
            finishInit(.failure(LxError.noSource))
            return
        }

        var list: [LxSourceInfo] = []
        for (platform, value) in rawSources {
            guard let dict = value as? [String: Any] else { continue }
            let type = dict["type"] as? String ?? "music"
            guard type == "music" else { continue }
            let actions = dict["actions"] as? [String] ?? ["musicUrl"]
            let qualities = (dict["qualitys"] as? [String])
                ?? (dict["qualities"] as? [String])
                ?? []
            list.append(
                LxSourceInfo(
                    platform: platform,
                    displayName: dict["name"] as? String ?? platform,
                    actions: actions,
                    qualities: qualities
                )
            )
        }
        finishInit(.success(list))
    }

    private func handleScriptResponse(_ object: [String: Any]) {
        guard let requestKey = object["requestKey"] as? String,
              let continuation = pending.removeValue(forKey: requestKey)
        else { return }

        guard object["status"] as? Bool == true,
              let result = object["result"] as? [String: Any]
        else {
            let message = object["errorMessage"] as? String ?? "脚本没有返回地址"
            continuation.resume(throwing: LxError.noURL(message))
            return
        }
        let data = result["data"] as? [String: Any]
        let url = (data?["url"] as? String) ?? (result["url"] as? String) ?? ""
        if url.isEmpty {
            continuation.resume(throwing: LxError.noURL("脚本没有返回地址"))
        } else {
            continuation.resume(returning: url)
        }
    }


    ///
    private func startHTTP(requestKey: String, url: String, options: [String: Any]) {
        guard let target = URL(string: url) else {
            deliverResponse(requestKey: requestKey, error: "invalid url", response: nil)
            return
        }

        var request = URLRequest(url: target)
        let method = (options["method"] as? String ?? "get").uppercased()
        request.httpMethod = method
        request.timeoutInterval = Self.parseHTTPTimeout(options["timeout"], cap: 60)

        var headers: [String: String] = [:]
        if let raw = options["headers"] as? [String: Any] {
            for (key, value) in raw { headers[key] = "\(value)" }
        }
        let hasHeader: (String) -> Bool = { name in
            headers.keys.contains { $0.lowercased() == name }
        }
        if !hasHeader("user-agent") {
            headers["User-Agent"] = "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/69.0.3497.100 Safari/537.36"
        }
        if !hasHeader("accept") {
            headers["Accept"] = "application/json"
        }

        let form = options["form"] as? [String: Any]
        let formData = options["formData"] as? [String: Any]
        let body = options["body"]
        let binary = options["binary"] as? Bool ?? false

        if method != "GET", method != "HEAD" {
            if let form, !form.isEmpty {
                request.httpBody = Self.formEncode(form).data(using: .utf8)
                if !hasHeader("content-type") {
                    headers["Content-Type"] = "application/x-www-form-urlencoded"
                }
            } else if let text = body as? String {
                request.httpBody = text.data(using: .utf8)
                if !hasHeader("content-type") {
                    headers["Content-Type"] = "application/json"
                }
            } else if let bodyArray = body as? [Any], JSONSerialization.isValidJSONObject(bodyArray) {
                request.httpBody = try? JSONSerialization.data(withJSONObject: bodyArray)
                if !hasHeader("content-type") {
                    headers["Content-Type"] = "application/json"
                }
            } else if let body, JSONSerialization.isValidJSONObject(body) {
                request.httpBody = try? JSONSerialization.data(withJSONObject: body)
                if !hasHeader("content-type") {
                    headers["Content-Type"] = "application/json"
                }
            } else if let encoded = (formData?["binary"] as? String) ?? (options["binary"] as? String),
                      let raw = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) {
                request.httpBody = raw
            }
        }

        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            self?.stateQueue.async {
                guard let self else { return }
                self.httpTasks.removeValue(forKey: requestKey)

                if let error {
                    self.deliverResponse(
                        requestKey: requestKey,
                        error: error.localizedDescription,
                        response: nil
                    )
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    self.deliverResponse(requestKey: requestKey, error: "no response", response: nil)
                    return
                }

                var headerMap: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    let name = "\(key)"
                    let text = "\(value)"
                    headerMap[name] = text
                    headerMap[name.lowercased()] = text
                }

                let payload: Any
                if binary {
                    payload = data?.base64EncodedString() ?? ""
                } else if let data,
                          let json = try? JSONSerialization.jsonObject(with: data) {
                    payload = json
                } else {
                    payload = data.map(Self.decodeText) ?? ""
                }

                self.deliverResponse(
                    requestKey: requestKey,
                    error: nil,
                    response: [
                        "statusCode": http.statusCode,
                        "statusMessage": HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
                        "headers": headerMap,
                        "body": payload,
                    ]
                )
            }
        }
        httpTasks[requestKey] = task
        touchLocked()
        task.resume()
    }

    private func deliverResponse(requestKey: String, error: String?, response: [String: Any]?) {
        var payload: [String: Any] = ["requestKey": requestKey]
        payload["error"] = error ?? NSNull()
        payload["response"] = response ?? NSNull()
        callNativeLocked("response", payload: payload)
    }

    private static func formEncode(_ form: [String: Any]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.map { pair in
            let key = pair.key
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let text = "\(pair.value)"
            let encodedValue = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
            return "\(encodedKey)=\(encodedValue)"
        }
        .joined(separator: "&")
    }

    static func parseHTTPTimeout(_ value: Any?, cap: TimeInterval) -> TimeInterval {
        var ms: Double?
        switch value {
        case let n as NSNumber: ms = n.doubleValue
        case let d as Double: ms = d
        case let s as String: ms = Double(s)
        default: ms = nil
        }
        guard let ms, ms.isFinite, ms > 0 else { return cap }
        return min(max(ms / 1000, 1), cap)
    }

    private static func decodeText(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x0631)))
        if let text = String(data: data, encoding: gbk) {
            return text
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func jsonObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object
    }


    private func finishInit(_ result: Result<[LxSourceInfo], Error>) {
        guard let continuation = initContinuation else {
            if case .success(let list) = result {
                earlyInited = list
            } else if case .failure(let error) = result {
                lastException = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            return
        }
        initContinuation = nil
        switch result {
        case .success(let list): continuation.resume(returning: list)
        case .failure(let error): continuation.resume(throwing: error)
        }
    }

    private func waitInited(timeout: TimeInterval) async throws -> [LxSourceInfo] {
        try await withCheckedThrowingContinuation { continuation in
            stateQueue.async { [self] in
                if let earlyInited {
                    self.earlyInited = nil
                    continuation.resume(returning: earlyInited)
                    return
                }
                initContinuation = continuation
                stateQueue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    guard let self else { return }
                    let message = self.lastException.map(Self.cleanException)
                        ?? self.lastConsoleMessage.map { String(localized: "脚本报错：\($0)") }
                        ?? "初始化超时：脚本没有上报 inited"
                    self.finishInit(.failure(LxError.scriptLoadFailed(message)))
                }
            }
        }
    }

    func shutdown() {
        stateQueue.async { [self] in
            pumping = false
            timers.values.forEach { $0.cancel() }
            timers.removeAll()
            httpTasks.values.forEach { $0.cancel() }
            httpTasks.removeAll()
            for (_, continuation) in pending {
                continuation.resume(throwing: LxError.runtimeUnavailable)
            }
            pending.removeAll()
            if let continuation = initContinuation {
                initContinuation = nil
                continuation.resume(throwing: LxError.runtimeUnavailable)
            }
        }
    }
}


enum LxCrypto {
    static func perform(op: String, dataB64: String, keyB64: String, ivB64: String, mode: String) -> String {
        guard let data = Data(base64Encoded: dataB64),
              let key = Data(base64Encoded: keyB64)
        else { return "" }
        let iv = Data(base64Encoded: ivB64)

        let options: CCOptions
        let lower = mode.lowercased()
        if lower.contains("cbc") {
            options = CCOptions(kCCOptionPKCS7Padding)
        } else {
            options = CCOptions(kCCOptionECBMode)
        }

        let operation = op == "dec" ? CCOperation(kCCDecrypt) : CCOperation(kCCEncrypt)
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var written = 0

        let status = out.withUnsafeMutableBytes { outPtr -> CCCryptorStatus in
            data.withUnsafeBytes { dataPtr in
                key.withUnsafeBytes { keyPtr in
                    if let iv, !iv.isEmpty {
                        return iv.withUnsafeBytes { ivPtr in
                            CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), options,
                                    keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                                    dataPtr.baseAddress, data.count,
                                    outPtr.baseAddress, outPtr.count, &written)
                        }
                    }
                    return CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), options,
                                   keyPtr.baseAddress, key.count, nil,
                                   dataPtr.baseAddress, data.count,
                                   outPtr.baseAddress, outPtr.count, &written)
                }
            }
        }

        guard status == kCCSuccess else { return "" }
        return out.prefix(written).base64EncodedString()
    }

    ///
    static func rsaEncrypt(dataB64: String, publicKeyPEM: String, padding: String = "RSA/ECB/NoPadding") -> String {
        guard let data = Data(base64Encoded: dataB64),
              let key = publicKey(fromPEM: publicKeyPEM)
        else { return "" }
        let algorithm: SecKeyAlgorithm = padding.contains("OAEP") ? .rsaEncryptionOAEPSHA1 : .rsaEncryptionRaw
        if let cipher = SecKeyCreateEncryptedData(key, algorithm, data as CFData, nil) {
            return (cipher as Data).base64EncodedString()
        }
        if algorithm != .rsaEncryptionPKCS1,
           let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, data as CFData, nil) {
            return (cipher as Data).base64EncodedString()
        }
        return ""
    }

    private static func publicKey(fromPEM pem: String) -> SecKey? {
        let body = pem
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----BEGIN RSA PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END RSA PUBLIC KEY-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let der = Data(base64Encoded: body) else { return nil }

        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        if let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil) {
            return key
        }
        guard let pkcs1 = pkcs1FromSPKI(der) else { return nil }
        return SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, nil)
    }

    /// DER: SEQUENCE { SEQUENCE { OID, NULL }, BIT STRING { RSAPublicKey } }
    private static func pkcs1FromSPKI(_ der: Data) -> Data? {
        var index = der.startIndex
        func readLength() -> Int? {
            guard index < der.endIndex else { return nil }
            let first = Int(der[index])
            index = der.index(after: index)
            if first < 0x80 { return first }
            let count = first & 0x7f
            guard count > 0, count <= 4,
                  der.distance(from: index, to: der.endIndex) >= count
            else { return nil }
            var value = 0
            for _ in 0..<count {
                value = (value << 8) | Int(der[index])
                index = der.index(after: index)
            }
            return value
        }

        guard index < der.endIndex, der[index] == 0x30 else { return nil }
        index = der.index(after: index)
        guard readLength() != nil else { return nil }
        guard index < der.endIndex, der[index] == 0x30 else { return nil }
        index = der.index(after: index)
        guard readLength() != nil else { return nil }
        while index < der.endIndex, der[index] != 0x03 {
            index = der.index(after: index)
        }
        guard index < der.endIndex else { return nil }
        index = der.index(after: index)
        guard readLength() != nil, index < der.endIndex else { return nil }
        index = der.index(after: index)  // unused bits
        return der[index...]
    }
}
