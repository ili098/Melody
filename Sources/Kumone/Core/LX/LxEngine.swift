import Foundation
import JavaScriptCore
import CryptoKit
import CommonCrypto
import Security

/// LX 音源引擎（单脚本实例）。
///
/// 协议与 LX Music / LX-Y-Music 一致：
/// 宿主注入 `globalThis.lx`（EVENT_NAMES / on / send / request /
/// utils.crypto / utils.buffer），脚本上报 `inited` 声明支持的平台，
/// 取流时宿主调它的 `request` 处理器，脚本返回直链。
///
/// 用系统自带的 JavaScriptCore，不额外带运行时。
@MainActor
final class LxEngine {
    let script: LxScript

    private let context: JSContext
    private var sources: [String: LxSourceInfo] = [:]
    /// 脚本执行时抛出的第一个异常。设置了 exceptionHandler 之后
    /// `context.exception` 永远是 nil，异常会被静默吞掉，最后只表现为
    /// 「初始化超时」——把原文留下来，报错才有意义。
    private var lastException: String?
    /// 脚本 console.error / warn 的最后一行。异步初始化失败时异常在 Promise
    /// 里被吞掉，宿主只能看到超时——把脚本自己打出来的错误带上，才知道原因。
    private var lastConsoleMessage: String?
    /// inited 可能在 `waitInited` 挂起之前就到了（脚本同步 send）。
    private var earlyInited: [LxSourceInfo]?

    private var initContinuation: CheckedContinuation<[LxSourceInfo], Error>?
    private var pending: [String: CheckedContinuation<String, Error>] = [:]
    private var requestSeq = 0
    /// 脚本用的 setTimeout / setInterval。JavaScriptCore 没有宿主定时器，
    /// 而 LX 的运行时（Electron 的 preload）是有的；不少源脚本会在初始化
    /// 阶段用 setTimeout 做延迟，缺了就直接卡在「不上报 inited」。
    private var timers: [Int: Task<Void, Never>] = [:]
    private var timerSeq = 0

    init(script: LxScript) throws {
        guard let context = JSContext() else { throw LxError.runtimeUnavailable }
        self.script = script
        self.context = context

        context.exceptionHandler = { [weak self] _, exception in
            let text = exception?.toString() ?? "unknown"
            print("[LX] JS 异常: \(text)")
            self?.lastException = text
        }

        installBridges()
        context.evaluateScript(Self.hostJS, withSourceURL: URL(fileURLWithPath: "lx-host.js"))
        context.setObject(
            [
                "name": script.name,
                "description": script.desc,
                "version": script.version,
                "author": script.author,
                "homepage": "",
                "rawScript": script.raw,
            ],
            forKeyedSubscript: "lxCurrentScriptInfo" as NSString
        )
    }

    /// 加载脚本并等它上报 inited。
    ///
    /// 超时给 12 秒：有的脚本初始化要请求两三个接口拿 token，6 秒在移动
    /// 网络下很容易刚好卡在边界上，表现就是「导入成功但一播就超时」。
    func load(timeout: TimeInterval = 15) async throws -> [LxSourceInfo] {
        lastException = nil
        lastConsoleMessage = nil
        earlyInited = nil
        context.evaluateScript("lx.currentScriptInfo = lxCurrentScriptInfo;")

        let result = context.evaluateScript(script.raw, withSourceURL: URL(fileURLWithPath: "\(script.name).js"))
        if let exception = context.exception {
            context.exception = nil
            throw LxError.scriptLoadFailed(exception.toString() ?? "未知错误")
        }
        _ = result

        // 脚本顶层如果直接抛错，异常在 exceptionHandler 里，inited 永远不会来。
        // 立刻把原文抛出去，而不是干等 6 秒再说「超时」。
        if let lastException {
            throw LxError.scriptLoadFailed(Self.cleanException(lastException))
        }

        let list = try await waitInited(timeout: timeout)
        guard !list.isEmpty else { throw LxError.noSource }
        sources = Dictionary(uniqueKeysWithValues: list.map { ($0.platform, $0) })
        return list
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

    /// 向脚本要直链。
    func musicURL(platform: String, info: [String: Any], quality: String) async throws -> String {
        requestSeq += 1
        let requestId = "req_\(requestSeq)"
        let payload: [String: Any] = [
            "type": quality,
            "quality": quality,
            "musicInfo": info,
        ]
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payload),
              let payloadJSON = String(data: payloadData, encoding: .utf8)
        else { throw LxError.noURL("参数编码失败") }

        let escapedPlatform = jsString(platform)
        let escapedPayload = jsString(payloadJSON)
        let escapedId = jsString(requestId)

        return try await withCheckedThrowingContinuation { continuation in
            pending[requestId] = continuation
            context.evaluateScript(
                "__lxRunRequest(\(escapedPlatform), \"musicUrl\", \(escapedPayload), \(escapedId));"
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                Task { @MainActor in
                    guard let self, let cont = self.pending.removeValue(forKey: requestId) else { return }
                    cont.resume(throwing: LxError.noURL("请求超时"))
                }
            }
        }
    }

    // MARK: - 桥

    private func installBridges() {
        let event: @convention(block) (String, String) -> Void = { [weak self] name, payload in
            guard let self else { return }
            Task { @MainActor in self.handleEvent(name: name, payload: payload) }
        }
        context.setObject(event, forKeyedSubscript: "lxBridgeEvent" as NSString)

        let request: @convention(block) (String, String, String) -> Void = { [weak self] url, options, id in
            guard let self else { return }
            Task { @MainActor in self.handleHTTP(url: url, optionsJSON: options, id: id) }
        }
        context.setObject(request, forKeyedSubscript: "lxBridgeRequest" as NSString)

        let result: @convention(block) (String, Bool, String) -> Void = { [weak self] id, ok, payload in
            guard let self else { return }
            Task { @MainActor in self.handleResult(id: id, ok: ok, payload: payload) }
        }
        context.setObject(result, forKeyedSubscript: "lxBridgeResult" as NSString)

        let crypto: @convention(block) (String, String, String, String, String) -> String = { op, data, key, iv, mode in
            LxCrypto.perform(op: op, dataB64: data, keyB64: key, ivB64: iv, mode: mode)
        }
        context.setObject(crypto, forKeyedSubscript: "lxBridgeCrypto" as NSString)

        let md5: @convention(block) (String) -> String = { text in
            Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        context.setObject(md5, forKeyedSubscript: "lxBridgeMd5" as NSString)

        let rsa: @convention(block) (String, String) -> String = { dataB64, keyPEM in
            LxCrypto.rsaEncrypt(dataB64: dataB64, publicKeyPEM: keyPEM)
        }
        context.setObject(rsa, forKeyedSubscript: "lxBridgeRsa" as NSString)

        let setTimer: @convention(block) (JSValue, Double, Int) -> NSNumber = { [weak self] fn, ms, repeating in
            guard let self else { return NSNumber(value: 0) }
            let id = MainActor.assumeIsolated {
                self.schedule(fn, milliseconds: ms, repeating: repeating != 0)
            }
            return NSNumber(value: id)
        }
        context.setObject(setTimer, forKeyedSubscript: "lxBridgeSetTimer" as NSString)

        let clearTimer: @convention(block) (Int) -> Void = { [weak self] id in
            guard let self else { return }
            MainActor.assumeIsolated { self.timers.removeValue(forKey: id)?.cancel() }
        }
        context.setObject(clearTimer, forKeyedSubscript: "lxBridgeClearTimer" as NSString)

        let log: @convention(block) (String, String) -> Void = { [weak self] level, text in
            guard let self else { return }
            MainActor.assumeIsolated {
                if level == "error" || level == "warn" {
                    self.lastConsoleMessage = text
                }
                print("[LX:\(self.script.name)/\(level)] \(text)")
            }
        }
        context.setObject(log, forKeyedSubscript: "lxBridgeLog" as NSString)
    }

    private func schedule(_ fn: JSValue, milliseconds: Double, repeating: Bool) -> Int {
        timerSeq += 1
        let id = timerSeq
        let interval = max(milliseconds, 0) / 1000
        // JSValue 不是 Sendable，包一层再过给 Task。
        let callback = JSCallbackBox(fn)
        let task = Task { @MainActor [weak self] in
            if repeating {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(interval))
                    guard !Task.isCancelled, self != nil else { return }
                    _ = callback.value.call(withArguments: [])
                }
            } else {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { return }
                _ = callback.value.call(withArguments: [])
                self.timers.removeValue(forKey: id)
            }
        }
        timers[id] = task
        return id
    }

    /// 脚本被卸载 / 引擎被丢弃时调用，否则定时器会一直挂在主 runloop 上。
    func shutdown() {
        timers.values.forEach { $0.cancel() }
        timers.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: LxError.runtimeUnavailable)
        }
        pending.removeAll()
        if let cont = initContinuation {
            initContinuation = nil
            cont.resume(throwing: LxError.runtimeUnavailable)
        }
    }

    private func handleEvent(name: String, payload: String) {
        guard name == "inited" else { return }
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            finishInit(.failure(LxError.scriptLoadFailed("inited 数据无法解析")))
            return
        }

        var list: [LxSourceInfo] = []
        if let rawSources = object["sources"] as? [String: Any] {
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
        }
        finishInit(.success(list), earlyIfIdle: true)
    }

    private func finishInit(_ result: Result<[LxSourceInfo], Error>, earlyIfIdle: Bool = false) {
        guard let cont = initContinuation else {
            // 脚本同步 send('inited') 时，`waitInited` 还没挂起。先存下来，
            // 等它挂起后立刻取走；否则这一发就被吞了，最后只能报超时。
            if earlyIfIdle, case .success(let list) = result {
                earlyInited = list
            }
            return
        }
        initContinuation = nil
        switch result {
        case .success(let list): cont.resume(returning: list)
        case .failure(let error): cont.resume(throwing: error)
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

    private func handleResult(id: String, ok: Bool, payload: String) {
        guard let cont = pending.removeValue(forKey: id) else { return }
        if ok, !payload.isEmpty {
            cont.resume(returning: payload)
        } else {
            cont.resume(throwing: LxError.noURL(payload))
        }
    }

    private func handleHTTP(url: String, optionsJSON: String, id: String) {
        let options = (optionsJSON.data(using: .utf8).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }) ?? [:]

        let method = (options["method"] as? String ?? "get").uppercased()
        // 脚本的 headers 里偶尔混进数字，按 [String: String] 强转会让整组
        // 头（包括 Cookie / Referer）全部丢掉，接口于是返回 403。
        var headers: [String: String] = [:]
        if let rawHeaders = options["headers"] as? [String: Any] {
            for (key, value) in rawHeaders {
                headers[key] = "\(value)"
            }
        }
        let timeoutMS = (options["timeout"] as? NSNumber)?.doubleValue ?? 15000
        let form = options["form"] as? [String: Any]
        let body = options["body"]
        let binary = (options["binary"] as? Bool) ?? false
        let responseType = options["responseType"] as? String ?? ""
        let wantsBinary = binary || responseType == "arraybuffer"

        guard let requestURL = URL(string: url) else {
            evaluate("__lxRejectHttp(\(jsString(id)), \"invalid url\");")
            return
        }

        var request = URLRequest(url: requestURL)
        request.httpMethod = method
        request.timeoutInterval = min(max(timeoutMS / 1000, 1), 60)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        // 与 LX 宿主一致：脚本没显式给 UA 时补一个桌面浏览器 UA。
        // URLSession 自己的 "CFNetwork" UA 会被不少音乐接口直接 403。
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(
                "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/69.0.3497.100 Safari/537.36",
                forHTTPHeaderField: "User-Agent"
            )
        }

        if method != "GET", method != "HEAD" {
            if let form, !form.isEmpty {
                var components = URLComponents()
                components.queryItems = form.map { URLQueryItem(name: $0.key, value: "\($0.value)") }
                request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                }
            } else if let body {
                if let dict = body as? [String: Any],
                   let encoded = dict["__lxBinary"] as? String,
                   let data = Data(base64Encoded: encoded) {
                    // 脚本用 Buffer / Uint8Array 当正文（加密请求体），
                    // JS 侧已经转成 base64，这里还原成真正的字节。
                    request.httpBody = data
                } else if let text = body as? String {
                    request.httpBody = text.data(using: .utf8)
                } else if let data = try? JSONSerialization.data(withJSONObject: body) {
                    request.httpBody = data
                    if request.value(forHTTPHeaderField: "Content-Type") == nil {
                        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    }
                }
            }
        }

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            Task { @MainActor in
                if let error {
                    self.evaluate("__lxRejectHttp(\(self.jsString(id)), \(self.jsString(error.localizedDescription)));")
                    return
                }
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 200
                let headersJSON: String
                if let http {
                    let dict = http.allHeaderFields.reduce(into: [String: String]()) { result, pair in
                        result["\(pair.key)".lowercased()] = "\(pair.value)"
                    }
                    headersJSON = (try? JSONSerialization.data(withJSONObject: dict))
                        .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                } else {
                    headersJSON = "{}"
                }
                let payload: String
                if wantsBinary {
                    payload = data?.base64EncodedString() ?? ""
                } else {
                    payload = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                }
                self.evaluate(
                    "__lxResolveHttp(\(self.jsString(id)), \(status), \(self.jsString(headersJSON)), \(self.jsString(payload)), \(wantsBinary ? 1 : 0));"
                )
            }
        }.resume()
    }

    private func evaluate(_ script: String) {
        context.evaluateScript(script)
    }

    private func jsString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let json = String(data: data, encoding: .utf8),
              json.count >= 2
        else { return "\"\"" }
        return String(json.dropFirst().dropLast())
    }

    // MARK: - 宿主 JS

    private static let hostJS = #"""
    (function () {
      if (globalThis.__kumoneLxHost) return;
      globalThis.__kumoneLxHost = true;

      var handlers = {};
      var pending = {};
      var seq = 0;

      // ——— console ———
      // JavaScriptCore 默认没有 console。源脚本几乎都会在初始化阶段打日志
      // （有的还把日志放在 Promise 里），一调用就抛 ReferenceError，而
      // 异常发生在异步回调里，宿主只能看到「初始化超时」。
      function logText(args) {
        var out = [];
        for (var i = 0; i < args.length; i++) {
          var item = args[i];
          if (typeof item === 'string') out.push(item);
          else if (item instanceof Error) out.push(String(item.message || item));
          else {
            try { out.push(JSON.stringify(item)); } catch (e) { out.push(String(item)); }
          }
        }
        return out.join(' ');
      }
      function makeLogger(level) {
        return function () {
          var text = logText(arguments);
          try { __lxBridgeLog(level, text); } catch (e) {}
        };
      }
      globalThis.console = {
        log: makeLogger('log'),
        info: makeLogger('info'),
        debug: makeLogger('debug'),
        warn: makeLogger('warn'),
        error: makeLogger('error'),
        trace: makeLogger('log'),
        group: makeLogger('log'),
        groupCollapsed: makeLogger('log'),
        groupEnd: function () {},
        table: makeLogger('log'),
        time: function () {},
        timeEnd: function () {},
        assert: function (ok, msg) { if (!ok) makeLogger('error')(msg || 'assertion failed'); }
      };

      // 少数脚本用 atob / btoa；JSC 不提供。
      globalThis.btoa = globalThis.btoa || function (input) {
        var text = String(input), bytes = new Uint8Array(text.length);
        for (var i = 0; i < text.length; i++) bytes[i] = text.charCodeAt(i) & 255;
        return bytesToB64(bytes);
      };
      globalThis.atob = globalThis.atob || function (input) {
        var bytes = b64ToBytes(String(input)), out = '';
        for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
        return out;
      };

      // ——— JSC 缺失的 Web API ———
      // 打包后的源脚本经常带 axios / crypto-js / 现代工具函数，它们会直接
      // 使用 TextEncoder、queueMicrotask、performance 之类。JSC 框架没有
      // 这些（Safari 才有），一调用就是 ReferenceError；异常又发生在
      // Promise 里，宿主只看到「没有上报 inited」。
      if (typeof TextEncoder === 'undefined') {
        globalThis.TextEncoder = function TextEncoder() {};
        TextEncoder.prototype.encode = function (input) {
          var text = input == null ? '' : String(input);
          var bytes = [];
          for (var i = 0; i < text.length; i++) {
            var code = text.charCodeAt(i);
            if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
              var next = text.charCodeAt(i + 1);
              if (next >= 0xDC00 && next <= 0xDFFF) {
                code = 0x10000 + ((code - 0xD800) << 10) + (next - 0xDC00);
                i++;
              }
            }
            if (code < 0x80) bytes.push(code);
            else if (code < 0x800) bytes.push(0xC0 | (code >> 6), 0x80 | (code & 0x3F));
            else if (code < 0x10000) bytes.push(0xE0 | (code >> 12), 0x80 | ((code >> 6) & 0x3F), 0x80 | (code & 0x3F));
            else bytes.push(0xF0 | (code >> 18), 0x80 | ((code >> 12) & 0x3F), 0x80 | ((code >> 6) & 0x3F), 0x80 | (code & 0x3F));
          }
          return new Uint8Array(bytes);
        };
        TextEncoder.prototype.encodeInto = function (input, destination) {
          var encoded = this.encode(input);
          destination.set(encoded.subarray(0, destination.length));
          return { read: String(input).length, written: Math.min(encoded.length, destination.length) };
        };
      }
      if (typeof TextDecoder === 'undefined') {
        globalThis.TextDecoder = function TextDecoder(encoding) {
          this.encoding = String(encoding || 'utf-8').toLowerCase();
        };
        TextDecoder.prototype.decode = function (input) {
          if (input == null) return '';
          return u8ToText(toU8(input));
        };
      }
      if (typeof queueMicrotask === 'undefined') {
        globalThis.queueMicrotask = function (fn) { Promise.resolve().then(fn); };
      }
      if (typeof Headers === 'undefined') {
        globalThis.Headers = function Headers(init) {
          this._map = {};
          if (init && typeof init.forEach === 'function') {
            var self = this;
            init.forEach(function (value, key) { self._map[String(key).toLowerCase()] = String(value); });
          } else if (init) {
            for (var key in init) this._map[String(key).toLowerCase()] = String(init[key]);
          }
        };
        Headers.prototype.get = function (key) {
          var value = this._map[String(key).toLowerCase()];
          return value === undefined ? null : value;
        };
        Headers.prototype.set = function (key, value) { this._map[String(key).toLowerCase()] = String(value); };
        Headers.prototype.append = function (key, value) {
          var name = String(key).toLowerCase();
          this._map[name] = this._map[name] ? this._map[name] + ', ' + value : String(value);
        };
        Headers.prototype.has = function (key) { return this._map[String(key).toLowerCase()] !== undefined; };
        Headers.prototype.delete = function (key) { delete this._map[String(key).toLowerCase()]; };
        Headers.prototype.forEach = function (fn) {
          for (var key in this._map) fn(this._map[key], key);
        };
      }
      if (typeof URLSearchParams === 'undefined') {
        globalThis.URLSearchParams = function URLSearchParams(init) {
          this._items = [];
          if (typeof init === 'string') {
            var text = init.charAt(0) === '?' ? init.slice(1) : init;
            var parts = text.split('&');
            for (var i = 0; i < parts.length; i++) {
              if (!parts[i]) continue;
              var index = parts[i].indexOf('=');
              var rawKey = index < 0 ? parts[i] : parts[i].slice(0, index);
              var rawValue = index < 0 ? '' : parts[i].slice(index + 1);
              this._items.push([
                decodeURIComponent(rawKey.replace(/\+/g, ' ')),
                decodeURIComponent(rawValue.replace(/\+/g, ' '))
              ]);
            }
          } else if (init && typeof init === 'object') {
            for (var key in init) this._items.push([String(key), String(init[key])]);
          }
        };
        URLSearchParams.prototype.append = function (key, value) {
          this._items.push([String(key), String(value)]);
        };
        URLSearchParams.prototype.set = function (key, value) {
          for (var i = 0; i < this._items.length; i++) {
            if (this._items[i][0] === String(key)) { this._items[i][1] = String(value); return; }
          }
          this.append(key, value);
        };
        URLSearchParams.prototype.get = function (key) {
          for (var i = 0; i < this._items.length; i++) {
            if (this._items[i][0] === String(key)) return this._items[i][1];
          }
          return null;
        };
        URLSearchParams.prototype.getAll = function (key) {
          var out = [];
          for (var i = 0; i < this._items.length; i++) {
            if (this._items[i][0] === String(key)) out.push(this._items[i][1]);
          }
          return out;
        };
        URLSearchParams.prototype.has = function (key) { return this.get(key) !== null; };
        URLSearchParams.prototype.delete = function (key) {
          this._items = this._items.filter(function (item) { return item[0] !== String(key); });
        };
        URLSearchParams.prototype.toString = function () {
          var out = [];
          for (var i = 0; i < this._items.length; i++) {
            out.push(encodeURIComponent(this._items[i][0]) + '=' + encodeURIComponent(this._items[i][1]));
          }
          return out.join('&');
        };
        URLSearchParams.prototype.forEach = function (fn) {
          for (var i = 0; i < this._items.length; i++) fn(this._items[i][1], this._items[i][0]);
        };
      }
      if (typeof performance === 'undefined') {
        globalThis.performance = { now: function () { return Date.now(); } };
      }
      if (typeof AbortController === 'undefined') {
        globalThis.AbortController = function AbortController() {
          var handlers = [];
          this.signal = {
            aborted: false,
            addEventListener: function (name, fn) { if (name === 'abort' && typeof fn === 'function') handlers.push(fn); },
            removeEventListener: function () {},
            onabort: null
          };
          this.abort = function () {
            if (this.signal.aborted) return;
            this.signal.aborted = true;
            var event = { type: 'abort', target: this.signal };
            if (typeof this.signal.onabort === 'function') this.signal.onabort(event);
            for (var i = 0; i < handlers.length; i++) handlers[i](event);
          };
        };
      }

      var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

      function bytesToB64(u8) {
        var out = '', i;
        for (i = 0; i < u8.length; i += 3) {
          var a = u8[i], b = i + 1 < u8.length ? u8[i + 1] : 0, c = i + 2 < u8.length ? u8[i + 2] : 0;
          out += B64[a >> 2];
          out += B64[((a & 3) << 4) | (b >> 4)];
          out += i + 1 < u8.length ? B64[((b & 15) << 2) | (c >> 6)] : '=';
          out += i + 2 < u8.length ? B64[c & 63] : '=';
        }
        return out;
      }

      function b64ToBytes(text) {
        var clean = String(text).replace(/[^A-Za-z0-9+/=]/g, '');
        var len = clean.length, pad = 0;
        if (len && clean[len - 1] === '=') pad++;
        if (len > 1 && clean[len - 2] === '=') pad++;
        var bytes = new Uint8Array(Math.floor(len * 3 / 4) - pad);
        var p = 0;
        for (var i = 0; i < len; i += 4) {
          var n = (B64.indexOf(clean[i]) << 18) |
                  (B64.indexOf(clean[i + 1]) << 12) |
                  ((clean[i + 2] === '=' ? 0 : B64.indexOf(clean[i + 2])) << 6) |
                  (clean[i + 3] === '=' ? 0 : B64.indexOf(clean[i + 3]));
          if (p < bytes.length) bytes[p++] = (n >> 16) & 255;
          if (p < bytes.length) bytes[p++] = (n >> 8) & 255;
          if (p < bytes.length) bytes[p++] = n & 255;
        }
        return bytes;
      }

      function toU8(input) {
        if (input == null) return new Uint8Array(0);
        if (input instanceof BufferLike) return input._u8;
        if (input instanceof Uint8Array) return input;
        if (input instanceof ArrayBuffer) return new Uint8Array(input);
        if (Array.isArray(input)) return new Uint8Array(input);
        if (typeof input === 'string') {
          var s = unescape(encodeURIComponent(input));
          var a = new Uint8Array(s.length);
          for (var i = 0; i < s.length; i++) a[i] = s.charCodeAt(i);
          return a;
        }
        if (input && input.buffer instanceof ArrayBuffer) return new Uint8Array(input.buffer);
        return new Uint8Array(0);
      }

      function u8ToText(u8) {
        var s = '';
        for (var i = 0; i < u8.length; i++) s += String.fromCharCode(u8[i]);
        try { return decodeURIComponent(escape(s)); } catch (e) { return s; }
      }

      // 请求选项必须变成纯 JSON。Buffer / Uint8Array 直接 JSON.stringify 会变成
      // {"type":"Buffer","data":[...]}，宿主再当 JSON 发出去，服务器直接拒。
      // 这里把二进制正文单独编码成 base64；同时补上 LX 默认的 UA / Accept——
      // 很多接口只看 UA，宿主默认的 CFNetwork UA 会被 403，脚本于是永远
      // 等不到 token，表现就是「没有上报 inited」。
      function lxBinaryB64(value) {
        if (value == null) return null;
        if (value instanceof BufferLike) return bytesToB64(value._u8);
        if (value instanceof Uint8Array) return bytesToB64(value);
        if (value instanceof ArrayBuffer) return bytesToB64(new Uint8Array(value));
        return null;
      }

      function serializeRequest(opts) {
        var headers = {};
        var sourceHeaders = opts.headers || {};
        // fetch 风格的 Headers 实例不能直接 for-in。
        if (typeof sourceHeaders.forEach === 'function' && !Array.isArray(sourceHeaders)) {
          var collected = {};
          sourceHeaders.forEach(function (value, key) { collected[key] = value; });
          sourceHeaders = collected;
        }
        for (var key in sourceHeaders) headers[key] = String(sourceHeaders[key]);
        var hasUA = false, hasAccept = false;
        for (var name in headers) {
          var lower = String(name).toLowerCase();
          if (lower === 'user-agent') hasUA = true;
          if (lower === 'accept') hasAccept = true;
        }
        if (!hasUA) headers['User-Agent'] = 'Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/69.0.3497.100 Safari/537.36';
        if (!hasAccept) headers['Accept'] = 'application/json';

        var payload = {
          method: String(opts.method || 'get'),
          headers: headers,
          binary: opts.binary === true,
          responseType: opts.responseType ? String(opts.responseType) : ''
        };
        if (typeof opts.timeout === 'number' && opts.timeout > 0) payload.timeout = opts.timeout;

        var binaryBody = lxBinaryB64(opts.body);
        if (binaryBody != null) payload.body = { __lxBinary: binaryBody };
        else if (opts.body != null) payload.body = opts.body;
        if (opts.form != null) payload.form = opts.form;
        if (opts.formData != null) payload.formData = opts.formData;
        return payload;
      }

      globalThis.lx = {
        version: '2.0.0',
        // LX 移动端里 env 是字符串 'mobile'，不是对象。源脚本会直接
        // `env === 'mobile'` / `env != 'mobile'` 判断，给对象会让它们走错分支。
        env: 'mobile',
        isMobile: true,
        isDesktop: false,
        currentScriptInfo: { name: '', description: '', version: '', author: '', homepage: '', rawScript: '' },
        EVENT_NAMES: { request: 'request', inited: 'inited', updateAlert: 'updateAlert' },
        on: function (name, fn) {
          if (typeof fn === 'function') handlers[name] = fn;
          return Promise.resolve();
        },
        send: function (name, data) {
          try {
            if (name === 'inited') __lxBridgeEvent('inited', JSON.stringify(data || {}));
          } catch (e) {}
          return Promise.resolve();
        },
        request: function (url, options, callback) {
          var opts = options || {};
          var id = 'r' + (++seq);
          var hasCallback = typeof callback === 'function';
          var promise = new Promise(function (resolve, reject) {
            pending[id] = function (err, resp) {
              if (hasCallback) {
                if (err) callback(err, null, null);
                else callback(null, resp, resp ? resp.body : null);
              } else if (err) {
                reject(new Error(String(err)));
              } else {
                resolve(resp);
              }
            };
          });
          try {
            var payload = serializeRequest(opts);
            __lxBridgeRequest(String(url), JSON.stringify(payload), id);
          } catch (e) {
            var cb = pending[id];
            delete pending[id];
            if (cb) cb(String(e), null);
          }
          return hasCallback ? function () {} : promise;
        },
        utils: {
          crypto: {
            md5: function (str) { return __lxBridgeMd5(String(str)); },
            randomBytes: function (size) {
              var n = size || 16;
              var out = new Uint8Array(n);
              for (var i = 0; i < n; i++) out[i] = Math.floor(Math.random() * 256);
              return new BufferLike(out);
            },
            aesEncrypt: function (buffer, mode, key, iv) {
              var out = __lxBridgeCrypto('enc', bytesToB64(toU8(buffer)), bytesToB64(toU8(key)), bytesToB64(toU8(iv)), String(mode));
              return new BufferLike(b64ToBytes(out));
            },
            aesDecrypt: function (buffer, mode, key, iv) {
              var out = __lxBridgeCrypto('dec', bytesToB64(toU8(buffer)), bytesToB64(toU8(key)), bytesToB64(toU8(iv)), String(mode));
              return new BufferLike(b64ToBytes(out));
            },
            rsaEncrypt: function (buffer, key) {
              var pem = typeof key === 'string' ? key : u8ToText(toU8(key));
              var out = __lxBridgeRsa(bytesToB64(toU8(buffer)), pem);
              return new BufferLike(b64ToBytes(out));
            }
          },
          buffer: {
            from: function () {
              var args = Array.prototype.slice.call(arguments);
              var last = args[args.length - 1];
              if (typeof last === 'string') {
                var val = args[0];
                var enc = last.toLowerCase();
                if (enc === 'base64') return new BufferLike(b64ToBytes(String(val)));
                if (enc === 'hex') {
                  var s = String(val), out = new Uint8Array(s.length / 2);
                  for (var i = 0; i < out.length; i++) out[i] = parseInt(s.substr(i * 2, 2), 16);
                  return new BufferLike(out);
                }
                if (enc === 'binary') {
                  var b = String(val), bin = new Uint8Array(b.length);
                  for (var j = 0; j < b.length; j++) bin[j] = b.charCodeAt(j);
                  return new BufferLike(bin);
                }
                return new BufferLike(toU8(String(val)));
              }
              return new BufferLike(toU8(args.length > 1 ? args : args[0]));
            },
            bufToString: function (buf, format) {
              var u8 = toU8(buf), f = String(format || 'utf8').toLowerCase();
              if (f === 'base64') return bytesToB64(u8);
              if (f === 'hex') {
                var hex = '';
                for (var i = 0; i < u8.length; i++) hex += ('0' + u8[i].toString(16)).slice(-2);
                return hex;
              }
              if (f === 'binary') {
                var s = '';
                for (var k = 0; k < u8.length; k++) s += String.fromCharCode(u8[k]);
                return s;
              }
              return u8ToText(u8);
            }
          }
        }
      };

      // ——— Node 风格的 Buffer ———
      // LX 的运行时里 `Buffer.from(...)` 返回真正的 Buffer，大量源脚本会直接
      // `buf.toString('base64')`。JSC 没有 Buffer，返回裸 ArrayBuffer 时
      // 这个调用就会抛错，脚本于是在初始化阶段静默失败。
      function BufferLike(input) {
        var u8 = toU8(input);
        this._u8 = u8;
        this.length = u8.length;
        for (var i = 0; i < u8.length; i++) this[i] = u8[i];
      }
      // 脚本经常把 buffer 直接丢给 WebCrypto / TextDecoder / 原生桥，
      // 这些地方读的是 `.buffer`、`.byteLength`，不是下标。
      Object.defineProperty(BufferLike.prototype, 'buffer', {
        get: function () { return this._u8.buffer; }
      });
      Object.defineProperty(BufferLike.prototype, 'byteLength', {
        get: function () { return this._u8.length; }
      });
      Object.defineProperty(BufferLike.prototype, 'byteOffset', {
        get: function () { return this._u8.byteOffset; }
      });
      BufferLike.prototype.toString = function (encoding, start, end) {
        var u8 = this._u8;
        if (start != null || end != null) {
          u8 = u8.subarray(start || 0, end == null ? u8.length : end);
        }
        var enc = String(encoding || 'utf8').toLowerCase();
        if (enc === 'base64') return bytesToB64(u8);
        if (enc === 'hex') {
          var hex = '';
          for (var i = 0; i < u8.length; i++) hex += ('0' + u8[i].toString(16)).slice(-2);
          return hex;
        }
        if (enc === 'binary' || enc === 'latin1') {
          var s = '';
          for (var j = 0; j < u8.length; j++) s += String.fromCharCode(u8[j]);
          return s;
        }
        return u8ToText(u8);
      };
      BufferLike.prototype.slice = function (start, end) {
        return new BufferLike(this._u8.subarray(start == null ? 0 : start, end == null ? this._u8.length : end));
      };
      BufferLike.prototype.subarray = BufferLike.prototype.slice;
      BufferLike.prototype.equals = function (other) {
        var a = toU8(other);
        if (a.length !== this._u8.length) return false;
        for (var i = 0; i < a.length; i++) if (a[i] !== this._u8[i]) return false;
        return true;
      };
      BufferLike.prototype.toJSON = function () {
        return { type: 'Buffer', data: Array.prototype.slice.call(this._u8) };
      };
      BufferLike.isBuffer = function (value) { return value instanceof BufferLike; };
      BufferLike.from = function () { return globalThis.lx.utils.buffer.from.apply(null, arguments); };
      BufferLike.alloc = function (size) { return new BufferLike(new Uint8Array(size || 0)); };
      BufferLike.concat = function (list) {
        var total = 0, i;
        for (i = 0; i < list.length; i++) total += toU8(list[i]).length;
        var out = new Uint8Array(total), offset = 0;
        for (i = 0; i < list.length; i++) {
          var part = toU8(list[i]);
          out.set(part, offset);
          offset += part.length;
        }
        return new BufferLike(out);
      };
      globalThis.Buffer = BufferLike;

      // ——— 宿主定时器 ———
      function runAsync(fn, args) {
        try {
          if (typeof fn === 'function') fn.apply(null, args);
          else if (typeof fn === 'string') (0, eval)(fn);
        } catch (e) {}
      }
      globalThis.setTimeout = function (fn, ms) {
        var extra = Array.prototype.slice.call(arguments, 2);
        return __lxBridgeSetTimer(function () { runAsync(fn, extra); }, Number(ms) || 0, 0);
      };
      globalThis.setInterval = function (fn, ms) {
        var extra = Array.prototype.slice.call(arguments, 2);
        return __lxBridgeSetTimer(function () { runAsync(fn, extra); }, Number(ms) || 0, 1);
      };
      globalThis.setImmediate = function (fn) {
        var extra = Array.prototype.slice.call(arguments, 1);
        return __lxBridgeSetTimer(function () { runAsync(fn, extra); }, 0, 0);
      };
      globalThis.clearTimeout = function (id) { __lxBridgeClearTimer(Number(id) || 0); };
      globalThis.clearInterval = globalThis.clearTimeout;
      globalThis.clearImmediate = globalThis.clearTimeout;

      // ——— fetch ———
      // 少数脚本用 fetch 而不是 lx.request。给一个基于 lx.request 的薄封装。
      globalThis.fetch = function (url, options) {
        return globalThis.lx.request(String(url), options || {}).then(function (resp) {
          var body = resp && typeof resp.body === 'string' ? resp.body : '';
          return {
            ok: !!resp && resp.statusCode >= 200 && resp.statusCode < 300,
            status: resp ? resp.statusCode : 0,
            headers: (resp && resp.headers) || {},
            url: String(url),
            text: function () { return Promise.resolve(body); },
            json: function () {
              try { return Promise.resolve(JSON.parse(body)); }
              catch (e) { return Promise.reject(e); }
            }
          };
        });
      };

      globalThis.process = { env: {}, platform: 'darwin', versions: {}, argv: [] };

      globalThis.__lxResolveHttp = function (id, statusCode, headersJson, body, isBinary) {
        var cb = pending[id];
        if (!cb) return;
        delete pending[id];
        var headers = {};
        try { headers = JSON.parse(headersJson || '{}'); } catch (e) { headers = {}; }
        // binary（responseType: 'arraybuffer' / binary: true）时宿主传的是
        // base64，这里还原成 Buffer；脚本拿到后直接按字节处理。
        if (isBinary) {
          try {
            cb(null, { statusCode: statusCode, headers: headers, body: new BufferLike(b64ToBytes(String(body || ''))) });
          } catch (e) { cb(String(e), null); }
          return;
        }
        // LX 的 resp.body 是「能解析就解析」的：官方示例里脚本直接
        // `resp.body.url` / `body.code`，不再 JSON.parse。以前这里原样传字符串，
        // 脚本读 body.code 得到 undefined，初始化 Promise 直接 reject，
        // 表现就是「脚本没有上报 inited」。
        var parsed = body;
        if (typeof body === 'string') {
          var text = body.replace(/^\uFEFF/, '').trim();
          var contentType = '';
          for (var key in headers) {
            if (String(key).toLowerCase() === 'content-type') {
              contentType = String(headers[key] || '').toLowerCase();
              break;
            }
          }
          var looksJSON = text.charAt(0) === '{' || text.charAt(0) === '[' ||
            contentType.indexOf('json') >= 0;
          if (looksJSON && text.length > 0) {
            try { parsed = JSON.parse(text); } catch (e) { parsed = body; }
          }
        }
        try {
          cb(null, { statusCode: statusCode, headers: headers, body: parsed });
        } catch (e) { cb(String(e), null); }
      };

      globalThis.__lxRejectHttp = function (id, message) {
        var cb = pending[id];
        if (!cb) return;
        delete pending[id];
        cb(new Error(message), null);
      };

      globalThis.__lxRunRequest = function (source, action, infoJson, requestId) {
        var handler = handlers['request'];
        if (!handler) {
          __lxBridgeResult(requestId, false, '脚本未注册 request 处理器');
          return;
        }
        var info;
        try { info = JSON.parse(infoJson); } catch (e) { info = {}; }
        var result;
        try {
          result = handler.call(globalThis.lx, { source: source, action: action, info: info });
        } catch (e) {
          __lxBridgeResult(requestId, false, String((e && e.message) || e));
          return;
        }
        Promise.resolve(result).then(function (value) {
          var url = '';
          if (typeof value === 'string') url = value;
          else if (value && typeof value.url === 'string') url = value.url;
          __lxBridgeResult(requestId, url.length > 0, url);
        }).catch(function (e) {
          __lxBridgeResult(requestId, false, String((e && e.message) || e));
        });
      };
    })();
    """#
}

/// LX 的 aes / base64 桥。输入输出都是 base64，避免在 JS 与原生之间传字节数组。
enum LxCrypto {
    static func perform(op: String, dataB64: String, keyB64: String, ivB64: String, mode: String) -> String {
        guard let data = Data(base64Encoded: dataB64),
              let key = Data(base64Encoded: keyB64)
        else { return "" }
        let iv = Data(base64Encoded: ivB64)

        let options: CCOptions
        switch mode.lowercased() {
        case "aes-128-ecb", "ecb":
            // LX 移动端 ECB 用的是 NoPadding（AES/ECB/NoPadding），
            // 脚本自己补零。这里再加 PKCS7 会多出一整块，签名必然对不上。
            options = CCOptions(kCCOptionECBMode)
        default:
            options = CCOptions(kCCOptionPKCS7Padding)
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

/// `JSValue` 不是 Sendable，脚本回调要跨进 `Task` 时用它包一层。
/// 生命周期与 LxEngine 绑定，`shutdown()` 会取消所有挂起的定时器。
final class JSCallbackBox: @unchecked Sendable {
    let value: JSValue

    init(_ value: JSValue) {
        self.value = value
    }
}
