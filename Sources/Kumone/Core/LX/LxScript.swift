import Foundation

/// 脚本头部注释解析结果。
struct LxScriptMeta {
    let name: String
    let desc: String
    let version: String
    let author: String
    let updateURL: String?
    let changelog: String?
    let homepage: String?
}

/// 一份 LX 音源脚本（就是 LX Music 里「自定义源」导入的那个 .js 文件）。
///
/// 脚本本身通过 `send(EVENT_NAMES.inited, { sources })` 上报支持哪些平台，
/// 播放时宿主调它的 `request` 处理器换回直链。
struct LxScript: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var desc: String
    var version: String
    var author: String
    var raw: String
    var enabled: Bool
    var order: Int
    var importedAt: Date
    /// 检测更新用的地址：脚本头部的 `@updateUrl` 注释优先，其次导入时的链接。
    /// Optional 字段，旧数据解码缺键不报错。
    var updateURL: String?

    /// 脚本头部的 `@name` / `@description` 等注释。
    static func parseMeta(_ raw: String) -> LxScriptMeta {
        func value(_ key: String) -> String {
            // 匹配 `* @name  xxx` 或 `// @name xxx`；大小写不敏感
            let pattern = "@\(key)\\s+([^\\r\\n*]+)"
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            else { return "" }
            let ns = raw as NSString
            guard let m = re.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges > 1 else { return "" }
            return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        }
        /// 多行块：从 `@key` 起到下一个 `@tag` 或注释结束，剥掉行首 `*`
        func block(_ key: String) -> String? {
            let pattern = "@\(key)\\s+(.*?)(?=\\n\\s*@|\\*/|$)"
            guard let re = try? NSRegularExpression(
                pattern: pattern,
                options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
            let ns = raw as NSString
            guard let m = re.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges > 1 else { return nil }
            let captured = ns.substring(with: m.range(at: 1))
            let lines = captured
                .components(separatedBy: "\n")
                .map { line in
                    line.trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "*"))
                        .trimmingCharacters(in: .whitespaces)
                }
                .filter { !$0.isEmpty }
            let joined = lines.joined(separator: "\n")
            return joined.isEmpty ? nil : joined
        }
        let update = value("updateUrl")
        let home = value("homepage")
        return LxScriptMeta(
            name: value("name"),
            desc: value("description"),
            version: value("version"),
            author: value("author"),
            updateURL: update.isEmpty ? nil : update,
            changelog: block("changelog"),
            homepage: home.isEmpty ? nil : home)
    }

    /// 远端版本是否比本地新。按点分数字段逐段比较，忽略 `v` 前缀；
    /// 本地没有版本号时视为 0，远端只要带了版本号就提示更新。
    static func isNewerVersion(_ remote: String, than local: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                .split(separator: ".")
                .map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let remoteParts = parts(remote)
        let localParts = parts(local)
        for index in 0..<max(remoteParts.count, localParts.count) {
            let r = index < remoteParts.count ? remoteParts[index] : 0
            let l = index < localParts.count ? localParts[index] : 0
            if r != l { return r > l }
        }
        return false
    }

    /// 从原文新建一条记录。
    /// `sourceURL`：从链接导入时记录下载地址，检测更新直接拉同一地址。
    static func make(raw: String, fileName: String? = nil, order: Int = 0,
                     sourceURL: String? = nil) -> LxScript {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let meta = parseMeta(text)
        let fallback = (fileName ?? "未命名音源")
            .replacingOccurrences(of: ".js", with: "")
        return LxScript(
            id: "lx_\(Int(Date().timeIntervalSince1970 * 1000))_\(Int.random(in: 100...999))",
            name: meta.name.isEmpty ? fallback : meta.name,
            desc: meta.desc,
            version: meta.version,
            author: meta.author,
            raw: text,
            enabled: true,
            order: order,
            importedAt: Date(),
            updateURL: meta.updateURL ?? sourceURL
        )
    }
}

/// 脚本上报的单个平台能力。
struct LxSourceInfo: Codable, Hashable {
    var platform: String        // wy / kw / kg / tx / mg
    var displayName: String
    var actions: [String]       // 一般就是 ["musicUrl"]
    var qualities: [String]     // 128k / 320k / flac / flac24bit ...

    var supportsMusicURL: Bool { actions.isEmpty || actions.contains("musicUrl") }
}

/// 一次取流的结果。
struct LxResolvedURL {
    var url: URL
    var scriptName: String
    var scriptID: String = ""
    /// 实际取到地址的平台：wy / tx / kw。跨平台换源后界面要能看出
    /// 「这首歌是从 QQ 拿的」，否则用户不知道换源有没有发生。
    var platform: String = "wy"
    var quality: String
    /// 之前有别的脚本失败，最终换到了这个脚本。
    var switched: Bool = false
    /// 实际音质低于设置里的偏好（脚本不支持更高档，或高档全部失败）。
    var degraded: Bool = false
    /// 本次一共试了几次（含失败）。
    var attemptCount: Int = 1
    /// 切换到这个源之前，上一个源失败的原因。换源提示要用它说清
    /// 「为什么换了」，否则用户只看到音源突然变了。
    var previousFailure: String?
}
