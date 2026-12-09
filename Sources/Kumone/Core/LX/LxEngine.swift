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
///
/// 线程模型（对齐 WellMusic 的 ScriptRunner，0.3.69 重写）：
/// 全部 JS 上下文操作与引擎状态都收敛在自有串行队列 `stateQueue` 上；
/// JS 原生回调在 JSC 调用线程同步分发——该线程就是发起 evaluateScript
/// 的 `stateQueue` 线程，因此不经过 `Task { @MainActor }` 跳转。0.3.68
/// 之前回调统一跳 MainActor，在 LiveContainer 这类非标准宿主里
/// concurrency 跳转不可靠，直接 BRK 闪退（播放歌曲、向 LX 拉取即崩）。
final class LxEngine {
    let script: LxScript
    /// 脚本上报更新提示（showUpdateAlert）时回调，主线程外发出
    var onUpdateAlert: ((_ scriptID: String, _ scriptName: String,
                         _ log: String, _ updateURL: String?) -> Void)?

    private let context: JSContext
    /// 引擎自有串行队列：JSContext 非线程安全，evaluateScript、回调处理、
    /// 状态变更必须严格串行（对齐 WellMusic 的 queue）。
    private let stateQueue = DispatchQueue(label: "kumone.lx.engine", qos: .userInitiated)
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
    private var timers: [Double: DispatchWorkItem] = [:]
    private var requestSeq = 0

    // MARK: 微任务泵
    //
    // JavaScriptCore 的 Promise 回调（微任务）在原生调用返回后**不会自动
    // 执行**——必须由宿主周期性 evaluate 一个空表达式把微任务队列抽干。
    // LX 音源脚本的所有 handler（inited 上报、取链）都是 async 函数，
    // preload 里 `handler(...).then(...)` 的回调全挂在微任务队列里：
    // 没有这个泵，`inited` 和取链 `response` 永远不会回来，表现就是
    // 「初始化超时」「已试 0 次」——与 WellMusic 的 pump 同源实现。
    private var pumping = false
    /// 最近一次 JS 侧有活动的时间。链路中间可能有纯 JS await 的间隙
    /// （此时没有在途 HTTP/定时器），靠它避免泵提前停摆。
    private var lastActivity = Date()

    init(script: LxScript) throws {
        guard let context = JSContext() else { throw LxError.runtimeUnavailable }
        self.script = script
        self.context = context

        context.exceptionHandler = { [weak self] _, exception in
            let text = exception?.toString() ?? "unknown"
            print("[LX] JS 异常: \(text)")
            // exceptionHandler 可能从任意 GC 线程来，记录走队列。
            self?.stateQueue.async { [weak self] in
                self?.lastException = text
            }
        }
    }

    // MARK: - 加载

    /// 注入 preload、执行脚本、等它上报 inited。
    ///
    /// 超时给 15 秒：有的脚本初始化要连拿两三个 token，移动网络下很容易
    /// 卡在边界上，表现就是「导入成功但一播就超时」。
    func load(timeout: TimeInterval = 15) async throws -> [LxSourceInfo] {
        // 脚本注入在 stateQueue 上同步执行（可能秒级），调用协程挂起等待，
        // 不阻塞发起线程。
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

                    // 脚本 inited 上报是 async 链（拿 token、探测接口），必须有人驱动
                    // 微任务，否则永远等不到。
                    startPumpingIfNeededLocked()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        let list = try await waitInited(timeout: timeout)
        guard !list.isEmpty else { throw LxError.noSource }
        // sources 在 load 成功后构建、之后只读，无需队列保护。
        // 同 platform 保留最后一次上报——个别聚合脚本会重复声明同一
        // 平台，Dictionary(uniqueKeysWithValues:) 遇重名直接 fatalError。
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
        try await withCheckedThrowingContinuation { continuation in
            stateQueue.async { [self] in
                requestSeq += 1
                let requestKey = "request__\(requestSeq)_\(Int.random(in: 1000...9999))"

                let data: [String: Any] = [
                    "source": platform,
                    "action": "musicUrl",
                    "info": [
                        // type 与 quality 双传（对齐 WellMusic）：旧脚本读 info.type，
                        // LX5 新脚本读 info.quality——只传 type 时新脚本拿到 undefined，
                        // 查接口表直接报「接口不存在」。
                        "type": quality,
                        "quality": quality,
                        "musicInfo": info,
                    ],
                ]

                pending[requestKey] = continuation
                // 取链 handler 是 async：脚本内部还要 lx.request 拿接口、解密、
                // 再回 response。第三方中转源两跳常见 5~10 秒，给足 20 秒
                // （对齐官方 lx-music-mobile），8 秒必超时。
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

    // MARK: - 微任务泵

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
        // 没有在途任务也再兜 2 秒：脚本链路中段可能只有纯 JS await，
        // 期间不出现 HTTP/定时器，过早停泵会把整条链冻在半路。
        if !busy && Date().timeIntervalSince(lastActivity) > 2 {
            pumping = false
            return
        }
        // evaluate 一个空表达式，JSC 在执行完同步代码后会把挂着的微任务
        // 全部排干——Promise.then 的回调就在这一拍里跑起来。
        _ = context.evaluateScript("void 0")
        pumpTickLocked()
    }

    private func touchLocked() {
        lastActivity = Date()
    }

    // MARK: - 运行时

    private func installRuntime() {
        guard let global = context.globalObject else { return }
        // 官方原生在注入 preload 前把四个别名都指向 globalThis。脚本里
        // `window.lx` / `global.lx` 的写法很常见，缺一个就 ReferenceError。
        for name in ["globalThis", "window", "self", "global"] {
            context.setObject(global, forKeyedSubscript: name as NSString)
        }

        // preload 末尾会 console.log，缺 console 会直接抛异常。同步写入：
        // 回调线程就是 stateQueue（脚本由该线程上的 evaluateScript 驱动），
        // 不做 actor 跳转（对齐 WellMusic）。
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

    /// 官方 preload 约定的原生入口。名字必须一字不差：
    /// 它在 lx_setup 里按固定名单取这些函数，取不到就 throw。
    private func installNativeCalls() {
        let nativeCall: @convention(block) (String?, String?, String?) -> Void = { [weak self] key, action, data in
            guard let self, let key, key == self.scriptKey else { return }
            // 回调线程就是发起 evaluateScript 的 stateQueue，同步分发
            //（对齐 WellMusic 的 nativeCall；不在 JS 调用栈里做 actor 跳转）。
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

        let rsa: @convention(block) (String, String, String) -> String = { text, key, padding in
            LxCrypto.rsaEncrypt(dataB64: text, publicKeyPEM: key, padding: padding)
        }
        context.setObject(rsa, forKeyedSubscript: "__lx_native_call__utils_rsa_encrypt" as NSString)

        // zlib 解压：preload 传字节数组 JSON，返回解压后字节数组 JSON。
        // 加密音源用它解压接口响应，缺了脚本一调用就抛错。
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

    /// 调 preload 暴露的反向入口。只在 stateQueue 上调用。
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
        // 同步 resolve 的 Promise（handler 不做任何异步操作）会在这次
        // evaluate 后立即排水，不用等 50ms 的泵。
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
                // 对齐官方：取消后也回投一次，脚本 abort() 之后的 await
                // 能立刻收到错误继续走，而不是挂到超时。
                deliverResponse(requestKey: requestKey, error: "canceled", response: nil)
            }
        case "response":
            handleScriptResponse(object)
        case "showUpdateAlert":
            // lx 标准机制：脚本自检发现新版本后 send(updateAlert) 上报
            // （对齐 lx-music 桌面版），宿主负责弹提示与替换脚本。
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
        // 宽容解析：脚本常把 timeout 传成字符串 "5000"，或直接缺失。
        // 解析不到就用 60 秒上限兜底，而不是秒失败。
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
                // 有的源用数组 body 发 POST，漏了它请求体就是空的。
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
                // formData.binary / binary 传 base64 时按二进制请求体发送
                // （官方 request.js 的二进制上传路径）。
                request.httpBody = raw
            }
        }

        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            // 回调线程任意：把响应处理投回 stateQueue（对齐 WellMusic），
            // 里面要做 JS 回投，不能脱离队列。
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

    /// `lx.request` 的 timeout 宽容解析：NSNumber / Double / String（"5000"）
    /// 都收，毫秒；非法或缺省给上限 60 秒，下限 1 秒兜底——脚本传 0 时
    /// 以前会变成「立即超时」，全部档位秒失败。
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

    /// 响应文本解码：优先 UTF-8，失败退 GBK（部分老接口是 GBK 编码）。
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
    /// LX 移动端默认 RSA/ECB/NoPadding：脚本自己把明文补到密钥长度，
    /// 再加 PKCS#1 v1.5 padding 会让密文长度和内容都变掉，服务器验签失败。
    /// 个别源会显式要 OAEP（RSA/ECB/OAEPWithSHA1AndMGF1Padding），按参数选；
    /// Raw 失败时退 PKCS#1 再试一次。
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
