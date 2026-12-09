import CryptoKit
import Foundation

/// 动态封面：从 Apple Music 专辑页取官方动图短片，下载成单个 mp4 落盘。
///
/// 链路（全程免鉴权）：iTunes Search 匹配专辑 → 专辑页内嵌数据取 HLS
/// 主列表 → 选短边不低于 768 的 avc1 变体 → EXT-X-MAP 指向的单个
/// fMP4 直接下载。同专辑曲目共用一个文件；匹配结果与视频文件分开
/// 缓存，匹配结果带 TTL（有值 30 天 / 无值 7 天），文件按 LRU 淘汰。
actor MotionCoverService {
    static let shared = MotionCoverService()

    private struct Record: Codable {
        /// HLS 主列表地址；nil 表示已确认无动态封面
        var url: String?
        var at: Double
    }

    private let timeout: TimeInterval = 15
    /// 变体短边下限（px）
    private let targetSize = 768
    private let maxFileBytes = 20 * 1024 * 1024
    private let cacheLimitBytes: Int64 = 200 * 1024 * 1024
    private let hitTTL: TimeInterval = 30 * 24 * 3600
    private let missTTL: TimeInterval = 7 * 24 * 3600
    /// 依次尝试的地区；专辑 ID 按区不同，详情页须用同一区
    private let storefronts = ["hk", "tw", "us"]
    /// iTunes Search 约 20 次/分钟限流
    private let searchInterval: TimeInterval = 3

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
        ]
        return URLSession(configuration: config)
    }()

    /// 匹配缓存（惰性读盘、每次写入即落盘）
    private var records: [String: Record]?
    private var lastSearchAt: TimeInterval = 0
    private struct ActiveTask {
        let id: UUID
        let task: Task<URL?, Never>
    }
    /// 进行中的解析任务，按曲目键合并；切歌时取消其他键的任务
    private var tasks: [String: ActiveTask] = [:]

    // MARK: - 缓存目录

    private var cacheDir: URL { MotionCoverCache.directory }

    private var recordsFile: URL {
        cacheDir.appendingPathComponent("records.json")
    }

    // MARK: - 键

    private static func normalize(_ text: String?) -> String {
        LyricMatching.normalize(text)
    }

    private static func trackKey(_ track: Track) -> String {
        "t|\(normalize(track.name))|\(normalize(track.artistNames))"
    }

    private static func albumKey(_ track: Track) -> String {
        let album = normalize(track.album.name)
        guard !album.isEmpty else { return "" }
        return "a|\(album)|\(normalize(track.artists.first?.name))"
    }

    // MARK: - 入口

    /// 取当前曲目的动态封面（本地文件或在线地址）；无动态封面或失败返回 nil。
    /// 顺序：本地已缓存直接用 → 网易在线地址（登录用户，国内直连可用，
    /// 立即返回，下载转后台供下次命中）→ 匹配并下载（需要可用网络环境）。
    /// 同一首歌并发请求合并成一个任务；切歌后旧任务被取消。
    func resolve(track: Track) async -> URL? {
        guard !track.name.trimmingCharacters(in: .whitespaces).isEmpty,
              !track.artists.isEmpty else { return nil }
        let key = Self.trackKey(track)
        for (k, active) in tasks where k != key {
            active.task.cancel()
            tasks[k] = nil
        }
        if let existing = tasks[key] { return await existing.task.value }
        let token = UUID()
        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            do {
                return try await self.resolveUncached(track, trackKey: key)
            } catch {
                // 失败（含取消）不写缓存：网络抖动下次还能重试
                return nil
            }
        }
        tasks[key] = ActiveTask(id: token, task: task)
        let result = await task.value
        if tasks[key]?.id == token, task.isCancelled || result != nil { tasks[key] = nil }
        return result
    }

    // MARK: - 解析主流程

    private func resolveUncached(_ track: Track, trackKey: String) async throws -> URL? {
        loadRecordsIfNeeded()

        let albumKey = Self.albumKey(track)

        // 已缓存的本地文件直接用（同专辑其他曲目共享同一份）
        if !albumKey.isEmpty, let record = records?[albumKey],
           !expired(record, now: Date().timeIntervalSince1970),
           let url = record.url, let file = cachedFile(url) {
            return file
        }
        if let record = records?[trackKey],
           !expired(record, now: Date().timeIntervalSince1970),
           let url = record.url, let file = cachedFile(url) {
            return file
        }

        // 网易动态封面（登录用户，国内直连可用）：拿到在线地址立即返回，
        // 匹配与下载转后台进行，完成后下次播放命中本地缓存。
        let amURL = records?[trackKey]?.url
        if let remote = await MusicAPI.songDynamicCover(songID: track.id),
           let url = URL(string: remote) {
            scheduleBackgroundDownload(
                track: track, trackKey: trackKey, albumKey: albumKey,
                knownURL: amURL)
            return url
        }

        // 没有网易动态封面：匹配 + 下载（需要能访问相关服务的网络环境）
        let videoURL = try await matchVideoURL(track)
        save(Record(url: videoURL, at: Date().timeIntervalSince1970), for: trackKey)
        // 专辑名一致才共享到专辑键，避免一首歌的误匹配扩散到整张专辑
        if let videoURL, !albumKey.isEmpty {
            save(Record(url: videoURL, at: Date().timeIntervalSince1970), for: albumKey)
        }
        guard let videoURL else { return nil }
        return try await download(videoURL)
    }

    /// 后台补齐匹配与下载：不阻塞当前播放，下次命中本地缓存
    private func scheduleBackgroundDownload(
        track: Track, trackKey: String, albumKey: String, knownURL: String?
    ) {
        Task {
            if let knownURL {
                _ = try? await self.download(knownURL)
            } else {
                guard let videoURL = try? await self.matchVideoURL(track) else { return }
                let now = Date().timeIntervalSince1970
                await self.save(Record(url: videoURL, at: now), for: trackKey)
                if let videoURL, !albumKey.isEmpty {
                    await self.save(Record(url: videoURL, at: now), for: albumKey)
                }
                _ = try? await self.download(videoURL)
            }
        }
    }

    private func expired(_ record: Record, now: TimeInterval) -> Bool {
        let ttl = record.url != nil ? hitTTL : missTTL
        return now - record.at > ttl
    }

    private func save(_ record: Record, for key: String) {
        records?[key] = record
        persistRecords()
    }

    // MARK: - 匹配缓存读写

    private func loadRecordsIfNeeded() {
        guard records == nil else { return }
        guard let data = try? Data(contentsOf: recordsFile),
              let decoded = try? JSONDecoder().decode([String: Record].self, from: data)
        else {
            records = [:]
            return
        }
        records = decoded
    }

    private func persistRecords() {
        guard let records,
              let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: recordsFile, options: .atomic)
    }

    // MARK: - iTunes Search + 专辑页

    /// 匹配曲目所属专辑并取动态封面主列表地址
    private func matchVideoURL(_ track: Track) async throws -> String? {
        let keyword = ([track.name] + track.artists.map(\.name))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty else { return nil }

        for storefront in storefronts {
            let songs = try await searchItunes(keyword, storefront: storefront)
                .filter { ($0.collectionId ?? 0) > 0 }
            guard !songs.isEmpty else { continue }
            let candidates = songs.map { song in
                LyricCandidate(
                    platform: .netease,
                    identifier: "\(song.collectionId ?? 0)",
                    title: song.trackName ?? "",
                    artist: song.artistName ?? "",
                    album: song.collectionName ?? "",
                    durationMS: song.trackTimeMillis ?? 0)
            }
            guard let best = LyricMatching.pickBest(candidates, for: track) else { continue }
            let collectionKey = "c|\(storefront)|\(best.identifier)"
            let collectionRecord = records?[collectionKey]
            let videoURL: String?
            if let collectionRecord, !expired(collectionRecord, now: Date().timeIntervalSince1970) {
                videoURL = collectionRecord.url
            } else {
                videoURL = try await fetchAlbumVideo(
                    collectionId: best.identifier, storefront: storefront)
                save(
                    Record(url: videoURL, at: Date().timeIntervalSince1970),
                    for: collectionKey)
            }
            return videoURL
        }
        return nil
    }

    private struct ItunesSong: Decodable {
        var trackName: String?
        var artistName: String?
        var collectionName: String?
        var trackTimeMillis: Int?
        var collectionId: Int?
    }

    /// 串行排队调用 iTunes Search（限流间隔内等待）
    private func searchItunes(_ term: String, storefront: String) async throws -> [ItunesSong] {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "country", value: storefront),
        ]
        guard let url = components?.url else { return [] }
        let wait = lastSearchAt + searchInterval - Date().timeIntervalSince1970
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        try Task.checkCancellation()
        lastSearchAt = Date().timeIntervalSince1970
        let (data, _) = try await session.data(from: url)
        let decoded = try? JSONDecoder().decode(ItunesSearchResponse.self, from: data)
        return decoded?.results ?? []
    }

    private struct ItunesSearchResponse: Decodable {
        var results: [ItunesSong]?
    }

    private struct AlbumPageEnvelope: Decodable {
        struct AlbumPageBody: Decodable {
            struct SectionContainer: Decodable {
                struct Section: Decodable {
                    struct SectionItem: Decodable {
                        struct VideoArtworkInfo: Decodable {
                            struct MotionLookup: Decodable {
                                struct MotionDetail: Decodable {
                                    var video: String?
                                }
                                var motionDetailSquare: MotionDetail?
                            }
                            /// JSON 键为 "dictionary"
                            var motionDictionary: MotionLookup?

                            enum CodingKeys: String, CodingKey {
                                case motionDictionary = "dictionary"
                            }
                        }
                        var videoArtwork: VideoArtworkInfo?
                    }
                    var sectionID: String?
                    var sectionItems: [SectionItem]?

                    enum CodingKeys: String, CodingKey {
                        case sectionID = "id"
                        case sectionItems = "items"
                    }
                }
                var sections: [Section]?
            }
            /// JSON 键为 "data"，值是 { sections: [...] }
            var content: SectionContainer?

            enum CodingKeys: String, CodingKey {
                case content = "data"
            }
        }
        var data: [AlbumPageBody]?
    }

    /// 专辑页内嵌数据里的动态封面 HLS 主列表地址；无动态封面返回 nil
    private func fetchAlbumVideo(collectionId: String, storefront: String) async throws -> String? {
        guard let url = URL(string: "https://music.apple.com/\(storefront)/album/x/\(collectionId)")
        else { return nil }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8)
        else { throw URLError(.badServerResponse) }
        let json = try Self.firstSerializedServerData(in: html)
        let page = try JSONDecoder().decode(AlbumPageEnvelope.self, from: Data(json.utf8))
        let header = page.data?.first?.content?.sections?.first {
            $0.sectionID?.hasPrefix("album-detail-header") == true
        }
        return header?.sectionItems?.first?.videoArtwork?.motionDictionary?.motionDetailSquare?.video
    }

    private static func firstSerializedServerData(in html: String) throws -> String {
        guard let start = html.range(of: #"id="serialized-server-data">"#),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex)
        else { throw URLError(.cannotParseResponse) }
        return String(html[start.upperBound..<end.lowerBound])
    }

    // MARK: - HLS → mp4

    private struct Variant {
        var size: Int
        var bandwidth: Int
        var url: URL
    }

    /// 选出短边不低于 targetSize 的最小 avc1 变体，同尺寸取码率最高；都不够时取最大的
    private func pickVariant(masterURL: URL) async throws -> URL {
        let text = try await fetchText(masterURL)
        let lines = text.components(separatedBy: .newlines)
        var variants: [Variant] = []
        for (index, line) in lines.enumerated() {
            guard line.hasPrefix("#EXT-X-STREAM-INF:"), line.contains("avc1"),
                  index + 1 < lines.count else { continue }
            let resolution = line.range(of: #"RESOLUTION=(\d+)x(\d+)"#)
                .map { line[$0].dropFirst("RESOLUTION=".count) }
                .map { $0.split(separator: "x").compactMap { Int($0) } }
            let width = resolution?.first ?? 0
            let height = resolution?.dropFirst().first ?? 0
            let uri = lines[index + 1]
            guard width > 0, height > 0, !uri.isEmpty, !uri.hasPrefix("#"),
                  let url = URL(string: uri, relativeTo: masterURL)?.absoluteURL
            else { continue }
            let bandwidth = line.range(of: #"BANDWIDTH=(\d+)"#)
                .map { Int(line[$0].dropFirst("BANDWIDTH=".count)) ?? 0 } ?? 0
            variants.append(Variant(size: min(width, height), bandwidth: bandwidth, url: url))
        }
        let eligible = variants.filter { $0.size >= targetSize }
        if let chosen = eligible.min(by: {
            $0.size != $1.size ? $0.size < $1.size : $0.bandwidth > $1.bandwidth
        }) { return chosen.url }
        guard let fallback = variants.max(by: {
            $0.size != $1.size ? $0.size < $1.size : $0.bandwidth < $1.bandwidth
        }) else { throw URLError(.badURL) }
        return fallback.url
    }

    /// 变体的所有分片都是同一个 fMP4 的字节区间，直接取 EXT-X-MAP 指向的整个文件
    private func resolveMp4URL(variantURL: URL) async throws -> URL {
        let text = try await fetchText(variantURL)
        guard let tagRange = text.range(of: #"#EXT-X-MAP:URI=""#) else {
            throw URLError(.badURL)
        }
        let rest = text[tagRange.upperBound...]
        guard let quoteStart = rest.firstIndex(of: "\""),
              let quoteEnd = rest[rest.index(after: quoteStart)...].firstIndex(of: "\""),
              quoteStart < quoteEnd
        else { throw URLError(.badURL) }
        let path = String(rest[rest.index(after: quoteStart)..<quoteEnd])
        guard let url = URL(string: path, relativeTo: variantURL)?.absoluteURL else {
            throw URLError(.badURL)
        }
        return url
    }

    private func fetchText(_ url: URL) async throws -> String {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8)
        else { throw URLError(.badServerResponse) }
        return text
    }

    // MARK: - 文件缓存

    /// 同专辑的曲目共用一个文件：主列表地址 sha1 前 20 位
    private func clipPath(for videoURL: String) -> URL {
        let digest = Insecure.SHA1.hash(data: Data(videoURL.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDir.appendingPathComponent("\(hex.prefix(20)).mp4")
    }

    /// 已缓存则刷新访问时间（保持 LRU 新鲜度）并返回；否则 nil
    private func cachedFile(_ videoURL: String) -> URL? {
        let file = clipPath(for: videoURL)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()], ofItemAtPath: file.path)
        return file
    }

    /// 确保本地有缓存文件：已缓存直接用，否则走「主列表 → 变体 → mp4 → 下载」
    private func ensureFile(_ videoURL: String) async throws -> URL? {
        if let cached = cachedFile(videoURL) { return cached }
        return try await download(videoURL)
    }

    /// 下载整个 fMP4 到缓存目录；临时文件写完再改名，避免残缺文件被当作命中
    private func download(_ videoURL: String) async throws -> URL {
        guard let masterURL = URL(string: videoURL) else { return URL(fileURLWithPath: "/dev/null") }
        let variantURL = try await pickVariant(masterURL: masterURL)
        let mp4URL = try await resolveMp4URL(variantURL: variantURL)
        let dest = clipPath(for: videoURL)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let request = URLRequest(url: mp4URL, timeoutInterval: timeout)
        // 流式下载到系统临时文件，不在内存里攒整个视频
        let (tempURL, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else {
            try? FileManager.default.removeItem(at: tempURL)
            throw URLError(.badServerResponse)
        }
        if http.expectedContentLength > maxFileBytes {
            try? FileManager.default.removeItem(at: tempURL)
            throw URLError(.badServerResponse)
        }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tempURL, to: dest)
        await trimCache()
        return dest
    }

    /// 按修改时间淘汰最久未用的文件，直到总量不超过上限
    private func trimCache() async {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: cacheDir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]))?
            .filter { $0.pathExtension == "mp4" } ?? []
        var entries: [(url: URL, size: Int, mtime: Date)] = []
        for file in files {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            else { continue }
            entries.append((file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast))
        }
        entries.sort { $0.mtime > $1.mtime }
        var total: Int64 = 0
        for entry in entries {
            total += Int64(entry.size)
            if total > cacheLimitBytes {
                try? FileManager.default.removeItem(at: entry.url)
            }
        }
    }
}


/// 动态封面缓存目录的统计与清理。FileManager 线程安全，存储页直接调用。
enum MotionCoverCache {
    static var directory: URL {
        let dir = KumonePaths.applicationSupport
            .appendingPathComponent("MotionCover", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func totalBytes() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey]))?
            .filter { $0.pathExtension == "mp4" } ?? []
        return files.reduce(Int64(0)) {
            $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }

    @discardableResult
    static func clear() -> Int64 {
        let size = totalBytes()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "mp4" || file.pathExtension == "part" {
            try? FileManager.default.removeItem(at: file)
        }
        return size
    }
}
