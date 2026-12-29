#if os(iOS)
import Foundation
import MelismaKit

/// 在线 TTML 歌词（AMLL TTML 库）。
///
/// 和 splayer-next 的 `resolveTTMLOverlay` 同一条思路，但**不参与首屏竞速**：
/// 平台的逐字歌词先上屏，这份在后台静默取回、解码、校验，通过才热替换。
/// 没有条目、版本对不上、网络失败，全部静默放弃——屏幕上那份歌词不受影响。
///
/// 之所以值得单独一路：TTML 是唯一带声部信息（`ttm:agent`）的格式，
/// 对唱歌词能左右分列，伴唱 `x-bg`、ruby、间奏也能一起还原。yrc / qrc /
/// krc 都只有一条时间轴，做不到这些。
enum TTMLProvider {
    /// 一份通过校验、可以直接装的 TTML。
    struct Upgrade {
        let document: LyricsDocument
        /// 文档时间相对播放时间的偏移（秒）。TTML 与基准整体差一个前奏时
        /// 用它对齐，装载后由歌词层加到播放时间上，逐字时间一起走。
        let shift: TimeInterval
        let origin: LyricOrigin
    }

    /// 作为「第一优先源」取回的 TTML：文档和原始文本都要，后者要交给
    /// MelismaKit 上屏并保留对唱 / 伴唱。
    struct Resolution {
        let document: LyricsDocument
        let text: String
    }

    /// 不依赖基准歌词，直接按当前歌曲取一份 TTML。给歌词匹配的优先级
    /// 链路用；取不到返回 nil，不影响后续 Apple / 平台兜底。
    static func resolve(track: Track) async -> Resolution? {
        guard let text = await fetch(track: track), !text.isEmpty,
              let document = try? await TTMLDecoder().decodeAsync(Data(text.utf8)),
              !document.groups.isEmpty else { return nil }
        return Resolution(document: document, text: text)
    }

    private static let base = "https://api.amll.dev/v1/lyrics/"
    /// 对齐 LX 取链的 8 秒硬超时：歌词是锦上添花，不能拖住任何东西。
    private static let timeout: TimeInterval = 8
    private static let userAgent = "Kumone/2.0.0 (iOS)"

    // MARK: - 对外入口

    /// 取这首歌的 TTML，解码并校验。`baseline` 是当前已上屏的歌词，
    /// 用来判断是不是同一个版本；没有基准时只信 id / 打分结果。
    static func upgrade(track: Track, baseline: ParsedLyrics?) async -> Upgrade? {
        guard let raw = await fetch(track: track), !raw.isEmpty else { return nil }
        guard let document = try? await TTMLDecoder().decodeAsync(Data(raw.utf8)),
              !document.groups.isEmpty else { return nil }

        var shift: TimeInterval = 0
        if let baseline, !baseline.lines.isEmpty {
            // TTML 的伴唱行是独立 group，不参与版本比对，否则基准里没有
            // 对应行，命中比例会被无谓拉低。
            let candidate = parsed(from: document)
            guard let checked = LyricMatching.verify(baseline: baseline, candidate: candidate)
            else { return nil }
            shift = checked.shift
        }

        let origin = LyricOrigin(
            platform: nil,
            format: .ttml,
            timeShiftMS: shift.isFinite
                ? Int((min(max(shift, -600), 600) * 1000).rounded())
                : 0,
            providerName: "AMLL TTML",
            wordTimed: document.isWordTimed)
        return Upgrade(document: document, shift: shift, origin: origin)
    }

    // MARK: - 取词

    /// 先按网易云 id 直取（精确），未命中再按歌名搜索。
    ///
    /// 云盘歌的 id 是上传条目，不能拿去撞公开曲库的 id——那种命中是
    /// 「同 id 不同歌」，校验也救不回来。云盘歌直接走搜索。
    private static func fetch(track: Track) async -> String? {
        let idKey = "id:\(track.id)"

        if !track.isCloud, track.id > 0 {
            let cached = await TTMLCache.shared.lookup(idKey)
            switch cached {
            case .hit(let text):
                return text
            case .negative:
                break
            case .miss:
                let result = await get(["ncmMusicId": String(track.id)])
                if let text = result.text {
                    await TTMLCache.shared.store(text, for: idKey)
                    return text
                }
                // 只有「明确没有」才记负缓存。超时 / 502 记进去等于
                // 这首歌 6 小时内都别再想升级，网络抖一下就永久错过。
                if result.definitive {
                    await TTMLCache.shared.store(nil, for: idKey)
                }
            }
        }

        let searchKey = "q:\(LyricMatching.normalize(track.name))|\(LyricMatching.normalize(track.artistNames))"
        let searched = await TTMLCache.shared.lookup(searchKey)
        switch searched {
        case .hit(let text):
            return text
        case .negative:
            return nil
        case .miss:
            let result = await search(track: track)
            if let text = result.text {
                await TTMLCache.shared.store(text, for: searchKey)
            } else if result.definitive {
                await TTMLCache.shared.store(nil, for: searchKey)
            }
            return result.text
        }
    }

    /// 按歌名 + 歌手搜候选，用和平台歌词同一套打分挑同一首，再按条目 id 取。
    private static func search(track: Track) async -> LyricResult {
        let keyword = ([track.name] + track.artists.map(\.name))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty else { return .none }
        guard let url = url(path: "search", query: [
            URLQueryItem(name: "q", value: keyword),
            URLQueryItem(name: "pageSize", value: "50"),
        ]) else { return .failed }

        let response = await request(url)
        guard case .ok(let data) = response,
              let page = try? JSONDecoder().decode(SearchResponse.self, from: data)
        else { return .failed }

        // 一个条目可能挂了多个歌名（中/日/英），每个都当成候选，
        // 让 `pickBest` 用当前歌名去对。
        let candidates: [LyricCandidate] = page.data.items.flatMap { item in
            item.musicNames.map { name in
                LyricCandidate(
                    platform: .netease,
                    identifier: String(item.id),
                    title: name,
                    artist: item.artistNames.joined(separator: " / "),
                    album: item.albumNames.first ?? "",
                    durationMS: 0)
            }
        }
        // 搜到了但一首都不像：这是明确结论，可以记负缓存。
        guard let best = LyricMatching.pickBest(candidates, for: track) else { return .none }
        return await get(["id": best.identifier])
    }

    private static func get(_ query: [String: String]) async -> LyricResult {
        guard let url = url(
            path: "get", query: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        else { return .failed }

        switch await request(url) {
        case .ok(let data):
            guard let response = try? JSONDecoder().decode(GetResponse.self, from: data)
            else { return .failed }
            let text = response.data.lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? .none : LyricResult(text: text)
        case .notFound:
            return .none
        case .failed:
            return .failed
        }
    }

    private static func url(path: String, query: [URLQueryItem]) -> URL? {
        var components = URLComponents(string: base + path)
        components?.queryItems = query
        return components?.url
    }

    private enum HTTPResult {
        case ok(Data)
        case notFound
        case failed
    }

    private static func request(_ url: URL) async -> HTTPResult {
        var urlRequest = URLRequest(url: url)
        urlRequest.timeoutInterval = timeout
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: urlRequest) else { return .failed }
        let (data, response) = result
        guard let http = response as? HTTPURLResponse else { return .failed }
        if http.statusCode == 404 { return .notFound }
        guard (200..<300).contains(http.statusCode) else { return .failed }
        return .ok(data)
    }

    /// 一次查询的结论。`definitive` 区分「确实没有」和「这次没问到」：
    /// 只有前者能写负缓存，后者必须留给下次播放重试。
    private struct LyricResult {
        let text: String?
        let definitive: Bool

        init(text: String?, definitive: Bool = true) {
            self.text = text
            self.definitive = definitive
        }

        static let none = LyricResult(text: nil)
        static let failed = LyricResult(text: nil, definitive: false)
    }

    // MARK: - 校验用映射

    /// 把 TTML 文档摊平成 `ParsedLyrics`，用于版本校验；Apple Music 的
    /// TTML 也走这里做同一套校验。
    /// 对唱信息、逐字时间一概不丢——真正的渲染仍用原始 `LyricsDocument`。
    static func parsed(from document: LyricsDocument) -> ParsedLyrics {
        var out = ParsedLyrics()
        out.lines = document.groups.enumerated().compactMap { index, group in
            let line = group.main
            // 多出来的伴唱被解码器提升成独立 group，比对时跳过：
            // 基准歌词里本来就没有它们。
            guard !line.isBackground, !line.text.isEmpty else { return nil }
            return LyricLine(
                id: index,
                time: line.range.start,
                end: max(line.range.end ?? line.range.start, line.range.start + 0.25),
                text: line.text,
                translation: line.translations.first?.text,
                romaji: line.romanizations.first?.text,
                furigana: nil,
                words: nil)
        }
        return out
    }

    // MARK: - 接口结构

    private struct GetResponse: Decodable {
        struct Payload: Decodable { let lyrics: String }
        let status: Int
        let data: Payload
    }

    private struct SearchResponse: Decodable {
        struct Item: Decodable {
            let id: Int64
            let musicNames: [String]
            let artistNames: [String]
            let albumNames: [String]
        }
        struct Payload: Decodable { let items: [Item] }
        let status: Int
        let data: Payload
    }
}

/// TTML 正负缓存：命中过的歌不再发请求，确认没有条目的歌短期内也不再问。
///
/// 和 `MusicURLCache` 不同，这里放在 actor 里：TTML 单条 20 KB 上下，
/// 首次读盘和写盘都不该压在主线程上。
actor TTMLCache {
    static let shared = TTMLCache()

    enum Lookup {
        case hit(String)
        /// 明确查过、没有条目。TTL 内直接放弃，避免每首歌都白跑一次搜索。
        case negative
        case miss
    }

    private struct Entry: Codable {
        var text: String?
        var savedAt: Date
    }

    /// 有词的留一周；没词的留 6 小时（新投稿随时可能补上）。
    private let positiveTTL: TimeInterval = 7 * 24 * 3600
    private let negativeTTL: TimeInterval = 6 * 3600
    private let limit = 200

    private var storage: [String: Entry] = [:]
    private var loaded = false

    func lookup(_ key: String) -> Lookup {
        loadIfNeeded()
        guard let entry = storage[key] else { return .miss }
        let ttl = entry.text == nil ? negativeTTL : positiveTTL
        guard Date().timeIntervalSince(entry.savedAt) < ttl else {
            storage[key] = nil
            return .miss
        }
        if let text = entry.text { return .hit(text) }
        return .negative
    }

    func store(_ text: String?, for key: String) {
        loadIfNeeded()
        storage[key] = Entry(text: text, savedAt: Date())
        prune()
        save()
    }

    private func prune() {
        let now = Date()
        storage = storage.filter { entry in
            let ttl = entry.value.text == nil ? negativeTTL : positiveTTL
            return now.timeIntervalSince(entry.value.savedAt) < ttl
        }
        guard storage.count > limit else { return }
        let keep = storage.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(limit)
        storage = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: Self.fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return }
        storage = decoded
    }

    private func save() {
        let directory = Self.fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(storage) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    private static var fileURL: URL {
        KumonePaths.applicationSupport.appendingPathComponent("ttml-cache.json")
    }
}
#endif
