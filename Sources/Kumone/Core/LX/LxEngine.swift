import Foundation
import JavaScriptCore
import CryptoKit
import CommonCrypto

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

    private var initContinuation: CheckedContinuation<[LxSourceInfo], Error>?
    private var pending: [String: CheckedContinuation<String, Error>] = [:]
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
    /// 超时给 6 秒：脚本初始化只是本地代码 + 一两次网络请求，正常几百毫秒
    /// 就完成了。等太久只会让用户以为「导入的音源没用」。
    func load(timeout: TimeInterval = 6) async throws -> [LxSourceInfo] {
        lastException = nil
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
        finishInit(.success(list))
    }

    private func finishInit(_ result: Result<[LxSourceInfo], Error>) {
        guard let cont = initContinuation else { return }
        initContinuation = nil
        switch result {
        case .success(let list): cont.resume(returning: list)
        case .failure(let error): cont.resume(throwing: error)
        }
    }

    private func waitInited(timeout: TimeInterval) async throws -> [LxSourceInfo] {
        try await withCheckedThrowingContinuation { continuation in
            initContinuation = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    // 等的时候脚本可能已经出错（异步回调里抛的），
                    // 那就报真实原因，别一律说「超时」。
                    let message = self.lastException.map(Self.cleanException)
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
        let headers = options["headers"] as? [String: String] ?? [:]
        let timeoutMS = (options["timeout"] as? NSNumber)?.doubleValue ?? 15000
        let form = options["form"] as? [String: Any]
        let body = options["body"]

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

        if method != "GET", method != "HEAD" {
            if let form, !form.isEmpty {
                var components = URLComponents()
                components.queryItems = form.map { URLQueryItem(name: $0.key, value: "\($0.value)") }
                request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                }
            } else if let body {
                if let text = body as? String {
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
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                self.evaluate(
                    "__lxResolveHttp(\(self.jsString(id)), \(status), \(self.jsString(headersJSON)), \(self.jsString(text)));"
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

      globalThis.lx = {
        version: '2.0.0',
        env: { platform: 'ios', version: '2.0.0' },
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
            __lxBridgeRequest(String(url), JSON.stringify(opts), id);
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
              return out.buffer;
            },
            aesEncrypt: function (buffer, mode, key, iv) {
              var out = __lxBridgeCrypto('enc', bytesToB64(toU8(buffer)), bytesToB64(toU8(key)), bytesToB64(toU8(iv)), String(mode));
              return b64ToBytes(out).buffer;
            },
            aesDecrypt: function (buffer, mode, key, iv) {
              var out = __lxBridgeCrypto('dec', bytesToB64(toU8(buffer)), bytesToB64(toU8(key)), bytesToB64(toU8(iv)), String(mode));
              return b64ToBytes(out).buffer;
            },
            rsaEncrypt: function () {
              throw new Error('rsaEncrypt is not supported');
            }
          },
          buffer: {
            from: function () {
              var args = Array.prototype.slice.call(arguments);
              var last = args[args.length - 1];
              if (typeof last === 'string') {
                var val = args[0];
                var enc = last.toLowerCase();
                if (enc === 'base64') return b64ToBytes(String(val)).buffer;
                if (enc === 'hex') {
                  var s = String(val), out = new Uint8Array(s.length / 2);
                  for (var i = 0; i < out.length; i++) out[i] = parseInt(s.substr(i * 2, 2), 16);
                  return out.buffer;
                }
                if (enc === 'binary') {
                  var b = String(val), bin = new Uint8Array(b.length);
                  for (var j = 0; j < b.length; j++) bin[j] = b.charCodeAt(j);
                  return bin.buffer;
                }
                return toU8(String(val)).buffer;
              }
              return toU8(args.length > 1 ? args : args[0]).buffer;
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

      globalThis.__lxResolveHttp = function (id, statusCode, headersJson, body) {
        var cb = pending[id];
        if (!cb) return;
        delete pending[id];
        try {
          cb(null, { statusCode: statusCode, headers: JSON.parse(headersJson), body: body });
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
            options = CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding)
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
}
