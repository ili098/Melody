#if os(iOS)
import Foundation
import MelismaKit

///
///
enum TTMLProvider {
    struct Upgrade {
        let document: LyricsDocument
        let shift: TimeInterval
        let origin: LyricOrigin
    }

    struct Resolution {
        let document: LyricsDocument
        let text: String
    }

    static func resolve(track: Track) async -> Resolution? {
        guard let text = await fetch(track: track), !text.isEmpty,
              let document = try? await TTMLDecoder().decodeAsync(Data(text.utf8)),
              !document.groups.isEmpty else { return nil }
        return Resolution(document: document, text: text)
    }

    private static let base = "https://api.amll.dev/v1/lyrics/"
    private static let timeout: TimeInterval = 8
    private static let userAgent = "Kumone/2.0.0 (iOS)"


    static func upgrade(track: Track, baseline: ParsedLyrics?) async -> Upgrade? {
        guard let raw = await fetch(track: track), !raw.isEmpty else { return nil }
        guard let document = try? await TTMLDecoder().decodeAsync(Data(raw.utf8)),
              !document.groups.isEmpty else { return nil }

        var shift: TimeInterval = 0
        if let baseline, !baseline.lines.isEmpty {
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


    ///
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


    static func parsed(from document: LyricsDocument) -> ParsedLyrics {
        var out = ParsedLyrics()
        out.lines = document.groups.enumerated().compactMap { index, group in
            let line = group.main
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

///
actor TTMLCache {
    static let shared = TTMLCache()

    enum Lookup {
        case hit(String)
        case negative
        case miss
    }

    private struct Entry: Codable {
        var text: String?
        var savedAt: Date
    }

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
