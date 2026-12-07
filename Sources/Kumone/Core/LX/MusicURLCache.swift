#if os(iOS)
import Foundation

/// 播放地址缓存：`歌曲id_音质` → URL。
///
/// 对齐 lx-y-music 的 `getMusicUrl` / `saveMusicUrl`（`utils/data.ts`）：
/// 它把解析出来的地址按 id + 音质落库，下次播放先查这里，命中就不再问
/// 脚本——这是它「切歌快」的重要原因之一。地址有签名时效，这里保留
/// 30 分钟、最多 200 条，过期或超量自动淘汰。
@MainActor
enum MusicURLCache {
    private struct Entry: Codable {
        var url: String
        var savedAt: Date
    }

    private static let ttl: TimeInterval = 30 * 60
    private static let limit = 200
    private static var storage: [String: Entry]?
    private static var loaded = false

    private static func key(_ trackID: Int, _ quality: String) -> String {
        "\(trackID)_\(quality.lowercased())"
    }

    static func url(trackID: Int, quality: String) -> URL? {
        loadIfNeeded()
        guard let entry = storage?[key(trackID, quality)] else { return nil }
        guard Date().timeIntervalSince(entry.savedAt) < ttl else {
            storage?[key(trackID, quality)] = nil
            return nil
        }
        return URL(string: entry.url)
    }

    static func remove(trackID: Int, quality: String) {
        loadIfNeeded()
        storage?[key(trackID, quality)] = nil
        save()
    }

    static func store(trackID: Int, quality: String, url: URL) {
        loadIfNeeded()
        storage?[key(trackID, quality)] = Entry(url: url.absoluteString, savedAt: Date())
        prune()
        save()
    }

    private static func prune() {
        guard var storage else { return }
        let now = Date()
        storage = storage.filter { now.timeIntervalSince($0.value.savedAt) < ttl }
        if storage.count > limit {
            let keep = storage
                .sorted { $0.value.savedAt > $1.value.savedAt }
                .prefix(limit)
            storage = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        self.storage = storage
    }

    private static var fileURL: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kumone", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("url-cache.json")
    }

    private static func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data)
        else {
            storage = [:]
            return
        }
        storage = decoded
    }

    private static func save() {
        guard let storage,
              let data = try? JSONEncoder().encode(storage) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
#endif
