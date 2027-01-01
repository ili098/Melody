import Foundation

struct LxScriptMeta {
    let name: String
    let desc: String
    let version: String
    let author: String
    let updateURL: String?
    let changelog: String?
    let homepage: String?
}

///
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
    var updateURL: String?

    static func parseMeta(_ raw: String) -> LxScriptMeta {
        func value(_ key: String) -> String {
            let pattern = "@\(key)\\s+([^\\r\\n*]+)"
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            else { return "" }
            let ns = raw as NSString
            guard let m = re.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges > 1 else { return "" }
            return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        }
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

struct LxSourceInfo: Codable, Hashable {
    var platform: String        // wy / kw / kg / tx / mg
    var displayName: String
    var actions: [String]
    var qualities: [String]     // 128k / 320k / flac / flac24bit ...

    var supportsMusicURL: Bool { actions.isEmpty || actions.contains("musicUrl") }
}

struct LxResolvedURL {
    var url: URL
    var scriptName: String
    var scriptID: String = ""
    var platform: String = "wy"
    var quality: String
    var switched: Bool = false
    var degraded: Bool = false
    var attemptCount: Int = 1
    var previousFailure: String?
}
