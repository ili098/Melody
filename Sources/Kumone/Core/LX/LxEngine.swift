import Foundation
import JavaScriptCore
import CryptoKit
import CommonCrypto
import Security

/// LX 音源引擎（单脚本实例）。
///
/// 直接跑 LX Music 官方的 `user-api-preload.js`（见 `LxPreload.swift`），
/// Swift 侧只实现它约定的原生函数。之前的自研 `globalThis.lx` 少了官方
/// preload 的环境约定（冻结 `lx`、伪装 `Function.prototype.toString`、
/// 禁用 `eval` / `Function`），不少市面脚本会在初始化阶段判断「环境异常」
/// 直接退出，表现就是导入成功但永远不上报 inited。
///
/// 协议（与 LX-Y-Music / lx-music-mobile 一致）：
/// - JS → 原生：`__lx_native_call__(key, action, data)`，action 为
///   `init` / `request` / `cancelRequest` / `response`；
/// - 原生 → JS：`__lx_native__(key, action, data)`，action 为
///   `request`（要直链）/ `response`（网络结果）/ `__set_timeout__`。
@MainActor
final class LxEngine {
    let script: LxScript

    private let context: JSContext
    /// 官方协议里每个脚本实例有一个随机 key，所有回调都要带回来核对。
    private let scriptKey = UUID().uuidString

    private var sources: [String: LxSourceInfo] = [:]
    /// 脚本执行时抛出的第一个异常。设置了 exceptionHandler 之后
    /// `context.exception` 永远是 nil，异常会被静默吞掉，最后只表现为
    /// 「初始化超时」——把原文留下来，报错才有意义。
    private var lastException: String?
    /// 脚本 console 的最后一行，异步失败时用来说明原因。
    private var lastConsoleMessage: String?
    /// inited 可能在 `waitInited` 挂起之前就到了（脚本同步 send）。
    private var earlyInited: [LxSourceInfo]?

    private var initContinuation: CheckedContinuation<[LxSourceInfo], Error>?
    /// 播放器向脚本要直链的挂起请求，key 与 JS 侧 requestKey 对应。
    private var pending: [String: CheckedContinuation<String, Error>] = [:]
    /// 脚本通过 lx.request 发起的网络请求，用于取消。
    private var httpTasks: [String: URLSessionDataTask] = [:]
    /// 脚本的 setTimeout。官方 preload 把定时器交给宿主，JS 里没有。
    private var timers: [Double: Task<Void, Never>] = [:]
    private var requestSeq = 0

    init(script: LxScript) throws {
        guard let context = JSContext() else { throw LxError.runtimeUnavailable }
        self.script = script
        self.context = context

        context.exceptionHandler = { [weak self] _, exception in
            let text = exception?.toString() ?? "unknown"
            print("[LX] JS 异常: \(text)")
            self?.lastException = text
        }

        installRuntime()
    }

    // MARK: - 加载

    /// 注入 preload、执行脚本、等它上报 inited。
    ///
    /// 超时给 15 秒：有的脚本初始化要连拿两三个 token，移动网络下很容易
    /// 卡在边界上，表现就是「导入成功但一播就超时」。
    func load(timeout: TimeInterval = 15) async throws -> [LxSourceInfo] {
        lastException = nil
        lastConsoleMessage = nil
        earlyInited = nil

        _ = context.evaluateScript(
            LxPreload.script,
            withSourceURL: URL(fileURLWithPath: "lx-preload.js")
        )
        try throwIfFailed("preload 执行失败")

        guard let setup = context.objectForKeyedSubscript("lx_setup"), setup.isObject else {
            throw LxError.runtimeUnavailable
        }
        // lx_setup 会在内部 delete 自己，整份 preload 只能装一次。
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

        let list = try await waitInited(timeout: timeout)
        guard !list.isEmpty else { throw LxError.noSource }
        sources = Dictionary(uniqueKeysWithValues: list.map { ($0.platform, $0) })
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

    /// JSC 的异常串通常带 `Error: ` 前缀和一行堆栈，界面上只留第一行。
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

    // MARK: - 取直链

    /// 向脚本要直链。走官方协议：JS 侧的 `lx.on('request')` 处理器。
    func musicURL(platform: String, info: [String: Any], quality: String) async throws -> String {
        requestSeq += 1
        let requestKey = "request__\(requestSeq)_\(Int.random(in: 1000...9999))"

        let data: [String: Any] = [
            "source": platform,
            "action": "musicUrl",
            "info": [
                "type": quality,
                "musicInfo": info,
            ],
        ]

        return try await withCheckedThrowingContinuation { continuation in
            pending[requestKey] = continuation
            callNative("request", payload: [
                "requestKey": requestKey,
                "data": data,
            ])
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                Task { @MainActor in
                    guard let self, let cont = self.pending.removeValue(forKey: requestKey) else { return }
                    cont.resume(throwing: LxError.noURL("请求超时"))
                }
            }
        }
    }

    // MARK: - 运行时

    private func installRuntime() {
        guard let global = context.globalObject else { return }
        // 官方原生在注入 preload 前把四个别名都指向 globalThis。脚本里
        // `window.lx` / `global.lx` 的写法很常见，缺一个就 ReferenceError。
        for name in ["globalThis", "window", "self", "global"] {
            context.setObject(global, forKeyedSubscript: name as NSString)
        }

        // preload 末尾会 console.log，缺 console 会直接抛异常。
        let console: @convention(block) (String) -> Void = { [weak self] text in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lastConsoleMessage = text
                print("[LX:\(self.script.name)] \(text)")
            }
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

    /// 官方 preload 约定的原生入口。名字必须一字不差：
    /// 它在 lx_setup 里按固定名单取这些函数，取不到就 throw。
    private func installNativeCalls() {
        let nativeCall: @convention(block) (String, String, JSValue) -> Void = { [weak self] key, action, data in
            guard let self else { return }
            let payload: String? = (data.isUndefined || data.isNull) ? nil : data.toString()
            Task { @MainActor in
                self.handleNativeCall(key: key, action: action, data: payload)
            }
        }
        context.setObject(nativeCall, forKeyedSubscript: "__lx_native_call__" as NSString)

        let setTimer: @convention(block) (Double, Double) -> Void = { [weak self] identifier, milliseconds in
            MainActor.assumeIsolated {
                guard let self else { return }
                let task = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(max(milliseconds, 0) * 1_000_000))
                    guard !Task.isCancelled else { return }
                    self.timers.removeValue(forKey: identifier)
                    self.callNative("__set_timeout__", payload: String(Int(identifier)))
                }
                self.timers[identifier] = task
            }
        }
        context.setObject(setTimer, forKeyedSubscript: "__lx_native_call__set_timeout" as NSString)
    }

    private func installUtils() {
        let str2b64: @convention(block) (String) -> String = { input in
            Data(input.utf8).base64EncodedString()
        }
        context.setObject(str2b64, forKeyedSubscript: "__lx_native_call__utils_str2b64" as NSString)

        // 返回 JSON 数组，preload 那边 JSON.parse 后包成 Uint8Array。
        let b642buf: @convention(block) (String) -> String = { input in
            let data = Data(base64Encoded: input, options: .ignoreUnknownCharacters) ?? Data()
            guard let json = try? JSONSerialization.data(withJSONObject: [UInt8](data)),
                  let text = String(data: json, encoding: .utf8)
            else { return "[]" }
            return text
        }
        context.setObject(b642buf, forKeyedSubscript: "__lx_native_call__utils_b642buf" as NSString)

        // preload 传进来的是 encodeURIComponent 之后的串，先还原再算 MD5。
        let str2md5: @convention(block) (String) -> String = { input in
            let decoded = input.removingPercentEncoding ?? input
            return Insecure.MD5.hash(data: Data(decoded.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
        }
        context.setObject(str2md5, forKeyedSubscript: "__lx_native_call__utils_str2md5" as NSString)

        // mode 是 Java 风格：'AES'（ECB/NoPadding）或
        // 'AES/CBC/PKCS7Padding'。LxCrypto 内部按含不含 cbc 判断。
        let aes: @convention(block) (String, String, String, String) -> String = { text, key, iv, mode in
            LxCrypto.perform(op: "enc", dataB64: text, keyB64: key, ivB64: iv, mode: mode)
        }
        context.setObject(aes, forKeyedSubscript: "__lx_native_call__utils_aes_encrypt" as NSString)

        let rsa: @convention(block) (String, String, String) -> String = { text, key, _ in
            LxCrypto.rsaEncrypt(dataB64: text, publicKeyPEM: key)
        }
        context.setObject(rsa, forKeyedSubscript: "__lx_native_call__utils_rsa_encrypt" as NSString)
    }

    /// 调 preload 暴露的反向入口。
    private func callNative(_ action: String, payload: Any?) {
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
    }

    private func handleNativeCall(key: String, action: String, data: String?) {
        guard key == scriptKey else { return }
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
            if let requestKey = object["requestKey"] as? String {
                httpTasks.removeValue(forKey: requestKey)?.cancel()
            }
        case "response":
            handleScriptResponse(object)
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

    /// 脚本对「要直链」的响应：`{ requestKey, status, result | errorMessage }`。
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

    // MARK: - 网络

    /// 脚本通过 `lx.request` 发起的请求。
    ///
    /// 对齐官方 `request.js`：默认 UA / Accept，POST 的 form 走
    /// x-www-form-urlencoded，body 是对象时按 JSON 发；响应先尝试
    /// JSON.parse，失败保留文本。
    private func startHTTP(requestKey: String, url: String, options: [String: Any]) {
        guard let target = URL(string: url) else {
            deliverResponse(requestKey: requestKey, error: "invalid url", response: nil)
            return
        }

        var request = URLRequest(url: target)
        let method = (options["method"] as? String ?? "get").uppercased()
        request.httpMethod = method
        let timeoutMS = (options["timeout"] as? NSNumber)?.doubleValue ?? 15000
        request.timeoutInterval = min(max(timeoutMS / 1000, 1), 60)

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
            } else if let body, JSONSerialization.isValidJSONObject(body) {
                request.httpBody = try? JSONSerialization.data(withJSONObject: body)
                if !hasHeader("content-type") {
                    headers["Content-Type"] = "application/json"
                }
            }
        }

        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            Task { @MainActor in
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
                    // RN 的 headers.map 是小写键，脚本写 resp.headers['set-cookie']
                    // 很常见，两份都给。
                    headerMap[name.lowercased()] = text
                }

                let payload: Any
                if binary {
                    payload = data?.base64EncodedString() ?? ""
                } else if let data,
                          let json = try? JSONSerialization.jsonObject(with: data) {
                    payload = json
                } else {
                    payload = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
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
        task.resume()
    }

    private func deliverResponse(requestKey: String, error: String?, response: [String: Any]?) {
        var payload: [String: Any] = ["requestKey": requestKey]
        payload["error"] = error ?? NSNull()
        payload["response"] = response ?? NSNull()
        callNative("response", payload: payload)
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

    private static func jsonObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object
    }

    // MARK: - 生命周期

    private func finishInit(_ result: Result<[LxSourceInfo], Error>) {
        guard let continuation = initContinuation else {
            // 脚本同步 send('inited') 时，waitInited 还没挂起。先存下来，
            // 等它挂起后立刻取走；否则这一发就被吞了，最后只能报超时。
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
        if let earlyInited {
            self.earlyInited = nil
            return earlyInited
        }
        return try await withCheckedThrowingContinuation { continuation in
            initContinuation = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    // 等的时候脚本可能已经出错（异步回调里抛的），
                    // 那就报真实原因，别一律说「超时」。
                    let message = self.lastException.map(Self.cleanException)
                        ?? self.lastConsoleMessage.map { String(localized: "脚本报错：\($0)") }
                        ?? "初始化超时：脚本没有上报 inited"
                    self.finishInit(.failure(LxError.scriptLoadFailed(message)))
                }
            }
        }
    }

    /// 脚本被卸载 / 引擎被丢弃时调用，否则定时器与请求会一直挂着。
    func shutdown() {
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


/// LX 的 aes / base64 桥。输入输出都是 base64，避免在 JS 与原生之间传字节数组。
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
            // 官方 preload 对 aes-128-ecb 传的是 'AES'（ECB / NoPadding），
            // 脚本自己补零；再加 PKCS7 会多出一整块，签名必然对不上。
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

    /// RSA 公钥加密。部分源脚本在请求签名里用 `lx.utils.crypto.rsaEncrypt`，
    /// 之前直接抛「不支持」，初始化就会失败。
    ///
    /// LX 移动端用的是 RSA/ECB/NoPadding：脚本自己把明文补到密钥长度，
    /// 再加 PKCS#1 v1.5 padding 会让密文长度和内容都变掉，服务器验签失败。
    /// 先按 NoPadding 来，只有密钥/长度不允许时才退回 PKCS#1。
    static func rsaEncrypt(dataB64: String, publicKeyPEM: String) -> String {
        guard let data = Data(base64Encoded: dataB64),
              let key = publicKey(fromPEM: publicKeyPEM)
        else { return "" }
        if let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, data as CFData, nil) {
            return (cipher as Data).base64EncodedString()
        }
        if let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, data as CFData, nil) {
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
        // 标准 PEM 是 X.509 SubjectPublicKeyInfo，SecKey 只吃 PKCS#1，
        // 先把 AlgorithmIdentifier 和 BIT STRING 头剥掉。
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
        // 跳过 AlgorithmIdentifier 的内容，找到 BIT STRING。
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
