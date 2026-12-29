#if os(iOS)
import Foundation
import MelismaKit

/// Apple Music TTML 歌词（聆澜卡密）。
///
/// 公开的 `amp-api` 目录接口现在只在带订阅态令牌时才返回 `relationships.lyrics`，
/// 所以实际取词走聆澜的 `/api/music/lyric`：先用 Apple 目录搜出歌曲 id，
/// 再带卡密换回 TTML。任何一步失败都返回 nil，由 `LyricResolver` 回落原有平台。
enum AppleMusicLyrics {
    private static let apiBase = "https://amp-api.music.apple.com"
    private static let webBase = "https://music.apple.com"
    private static let storefront = "cn"
    private static let language = "zh-Hans-CN"
    private static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/126.0 Safari/537.36"

    private static let queryAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&+=")
        return set
    }()

    // MARK: - 取词

    static func resolve(track: Track, card: String, apiOrigin: String) async -> ProviderLyric? {
        guard let songID = await songID(for: track) else { return nil }

        // 两条通道并发取：聆澜卡密的 TTML 常常是「行级」，Apple 公开目录
        // 里反而是逐字。只认卡密会丢掉逐字高亮（角标写着逐字、整行却不扫光）。
        // 优先用逐字版本，两边都只有行时间时才用卡密那份。
        async let cardText = cardTTML(songID: songID, card: card, apiOrigin: apiOrigin)
        async let publicText = publicTTML(songID: songID)
        let (card, pub) = await (cardText, publicText)
        let candidates = [pub, card].compactMap { $0 }.filter { !$0.isEmpty }

        var best: (ttml: String, document: LyricsDocument)?
        for text in candidates {
            guard let document = try? await TTMLDecoder().decodeAsync(Data(text.utf8)),
                  !document.groups.isEmpty,
                  document.groups.allSatisfy({ group in
                      group.main.range.start.isFinite
                          && (group.main.range.end?.isFinite ?? true)
                          && group.main.words.allSatisfy {
                              $0.range.start.isFinite && ($0.range.end?.isFinite ?? true)
                          }
                  }) else { continue }
            if best == nil || (!best!.document.isWordTimed && document.isWordTimed) {
                best = (text, document)
            }
        }
        guard let best else { return nil }
        let ttml = best.ttml
        let document = best.document

        let converted = parsed(from: document)
        guard !converted.lines.isEmpty else { return nil }
        return ProviderLyric(
            platform: .appleMusic,
            format: .ttml,
            lyrics: converted,
            rawLRC: "",
            neteaseResponse: nil,
            providerName: "Apple Music",
            rawTTML: ttml)
    }

    /// 提前把开发者令牌取回来，避免第一首歌被 8 秒上限截断后回落。
    static func prewarm() {
        Task { _ = await TokenCache.shared.token() }
    }

    /// 保存卡密前验证一次：和插件一样用 `/api/music/sources` 看服务端是否认这个 key。
    static func verify(card: String, apiOrigin: String) async -> Bool {
        guard !card.isEmpty,
              let url = endpoint("/api/music/sources", apiOrigin: apiOrigin) else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(card, forHTTPHeaderField: "x-api-key")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { return false }
        return envelope.code == nil || envelope.code == 200
    }

    // MARK: - 目录搜索

    private static func songID(for track: Track) async -> String? {
        let keyword = ([track.name] + track.artists.map(\.name))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty,
              let encoded = keyword.addingPercentEncoding(withAllowedCharacters: queryAllowed),
              let url = URL(string:
                  "\(apiBase)/v1/catalog/\(storefront)/search"
                  + "?term=\(encoded)&types=songs&limit=25&l=\(language)"),
              let token = await TokenCache.shared.token(),
              let data = await getJSON(url, token: token),
              let response = try? JSONDecoder().decode(SearchResponse.self, from: data)
        else { return nil }

        let candidates = (response.results?.songs?.data ?? []).compactMap { song -> LyricCandidate? in
            guard let attributes = song.attributes else { return nil }
            return LyricCandidate(
                platform: .appleMusic,
                identifier: song.id,
                title: attributes.name ?? "",
                artist: attributes.artistName ?? "",
                album: attributes.albumName ?? "",
                durationMS: attributes.durationInMillis ?? 0)
        }
        return LyricMatching.pickBest(candidates, for: track)?.identifier
    }

    private static func getJSON(_ url: URL, token: String) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(webBase, forHTTPHeaderField: "Origin")
        request.setValue("\(webBase)/", forHTTPHeaderField: "Referer")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 401 || http.statusCode == 403 {
            await TokenCache.shared.invalidate()
            return nil
        }
        guard (200..<300).contains(http.statusCode) else { return nil }
        return data
    }

    // MARK: - 取 TTML

    /// 聆澜服务端返回 `{ code, data: { lyric } }`，`lyric` 就是 TTML。
    private static func cardTTML(songID: String, card: String, apiOrigin: String) async -> String? {
        guard !card.isEmpty,
              let url = endpoint("/api/music/lyric", apiOrigin: apiOrigin) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // wrapper 侧要实时拉苹果歌词，给足时间，别用 8 秒卡死。
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("application/json", forHTTPHeaderField: "accept")
        request.setValue(card, forHTTPHeaderField: "x-api-key")
        request.httpBody = try? JSONSerialization.data(
            withJSONObject: ["source": "am", "musicId": songID])
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.code == nil || envelope.code == 200 else { return nil }
        let ttml = envelope.data?.lyric ?? envelope.data?.ttml
        return ttml?.isEmpty == false ? ttml : nil
    }

    /// 公开目录歌词：Apple 只对部分请求返回，拿不到就算了。
    private static func publicTTML(songID: String) async -> String? {
        guard let token = await TokenCache.shared.token(),
              let url = URL(string:
                  "\(apiBase)/v1/catalog/\(storefront)/songs/\(songID)"
                  + "?include=lyrics&l=\(language)"),
              let data = await getJSON(url, token: token),
              let response = try? JSONDecoder().decode(SongResponse.self, from: data)
        else { return nil }
        return response.data.first?.relationships?.lyrics?.data.first?.attributes.ttml
    }

    private static func endpoint(_ path: String, apiOrigin: String) -> URL? {
        let base = apiOrigin.isEmpty ? AppleMusicEndpoint.defaultAPIOrigin : apiOrigin
        guard let baseURL = URL(string: base) else { return nil }
        return URL(string: path, relativeTo: baseURL)?.absoluteURL
    }

    // MARK: - 映射

    /// 把 TTML 文档摊平成匹配层要的行结构。真正的上屏走原始 TTML，
    /// 这里只用于打分、版本校验和没有 MelismaKit 面板时的回退。
    private static func parsed(from document: LyricsDocument) -> ParsedLyrics {
        var out = ParsedLyrics()
        out.lines = document.groups.enumerated().compactMap { index, group in
            let line = group.main
            guard !line.isBackground, !line.text.isEmpty else { return nil }
            let words: [LyricWord]? = line.isWordTimed
                ? line.words.map {
                    LyricWord(text: $0.text, start: $0.range.start, duration: $0.range.duration ?? 0)
                }
                : nil
            return LyricLine(
                id: index,
                time: line.range.start,
                end: max(line.range.end ?? line.range.start, line.range.start + 0.25),
                text: line.text,
                translation: line.translations.first?.text,
                romaji: line.romanizations.first?.text,
                furigana: nil,
                words: words)
        }
        return out
    }

    // MARK: - 令牌

    /// 从 Apple Music 网页主脚本里取 `AMPWebPlay` 开发者令牌，缓存 45 分钟。
    private actor TokenCache {
        static let shared = TokenCache()

        private var token: String?
        private var expiresAt = Date.distantPast

        func token() async -> String? {
            if let token, Date() < expiresAt { return token }
            guard let fetched = await AppleMusicLyrics.fetchDeveloperToken() else { return nil }
            token = fetched
            expiresAt = Date().addingTimeInterval(45 * 60)
            return fetched
        }

        func invalidate() {
            token = nil
            expiresAt = .distantPast
        }
    }

    fileprivate static func fetchDeveloperToken() async -> String? {
        guard let html = await text("\(webBase)/\(storefront)/browse", timeout: 10),
              let path = firstMatch(#"<script[^>]+src="(/assets/index[^"]+\.js)""#, in: html),
              let scriptURL = URL(string: path, relativeTo: URL(string: webBase))?.absoluteURL,
              let script = await text(scriptURL.absoluteString, timeout: 12)
        else { return nil }
        return jwt(in: script)
    }

    private static func text(_ urlString: String, timeout: TimeInterval) async -> String? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/javascript,*/*", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func jwt(in script: String) -> String? {
        let pattern = #"eyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = script as NSString
        let tokens = regex.matches(in: script, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
        return tokens.first(where: isWebPlayToken) ?? tokens.first
    }

    private static func isWebPlayToken(_ token: String) -> Bool {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return false }
        var payload = String(parts[1])
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        payload = payload
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return json["iss"] as? String == "AMPWebPlay"
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(
            in: text, range: NSRange(location: 0, length: ns.length)),
            match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    // MARK: - 接口结构

    private struct Envelope: Decodable {
        struct Payload: Decodable {
            let lyric: String?
            let ttml: String?
        }
        let code: Int?
        let message: String?
        let data: Payload?
    }

    private struct SearchResponse: Decodable {
        struct Results: Decodable { let songs: Songs? }
        struct Songs: Decodable { let data: [Song]? }
        struct Song: Decodable {
            let id: String
            let attributes: Attributes?
        }
        struct Attributes: Decodable {
            let name: String?
            let artistName: String?
            let albumName: String?
            let durationInMillis: Int?
        }
        let results: Results?
    }

    private struct SongResponse: Decodable {
        struct Song: Decodable {
            let relationships: Relationships?
        }
        struct Relationships: Decodable { let lyrics: Lyrics? }
        struct Lyrics: Decodable { let data: [Entry] }
        struct Entry: Decodable { let attributes: Attributes }
        struct Attributes: Decodable { let ttml: String? }
        let data: [Song]
    }
}

/// 导入的聆澜 Apple Music 音源文件里能读到的配置。
///
/// 这里不执行插件（Ceru 宿主 API 与本 App 完全不同），只从 manifest 里取
/// 名称、版本和服务端地址，避免把服务端地址硬编码在 App 里。
struct AppleMusicSourceConfig {
    let name: String
    let version: String
    let apiOrigin: String

    static func parse(_ raw: String) -> AppleMusicSourceConfig? {
        guard raw.contains("manifestVersion"), raw.contains("ceru.apple-music") else { return nil }
        let manifest = firstMatch(#"exports\.manifest\s*=\s*\{([\s\S]*?)\n\};"#, in: raw) ?? raw
        let name = firstMatch(#"\bname\s*:\s*"([^"]+)""#, in: manifest) ?? "Apple Music"
        let version = firstMatch(#"\bversion\s*:\s*"([^"]+)""#, in: manifest) ?? ""
        let origin = firstMatch(#"apiOrigin\s*\|\|\s*"([^"]+)""#, in: raw)
            ?? AppleMusicEndpoint.defaultAPIOrigin
        guard let url = URL(string: origin),
              let scheme = url.scheme,
              scheme == "https" || scheme == "http" else { return nil }
        return AppleMusicSourceConfig(name: name, version: version, apiOrigin: origin)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(
            in: text, range: NSRange(location: 0, length: ns.length)),
            match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }
}
#endif
