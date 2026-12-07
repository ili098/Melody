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
        /// 产出这个地址的脚本。命中时如果它已在黑名单里，说明这条地址
        /// 已经死过一次——直接删掉当未命中处理。
        var scriptID: String = ""
    }

    private static let ttl: TimeInterval = 30 * 60
    private static let limit = 200
    private static var storage: [String: Entry]?
    private static var loaded = false

    private static func key(_ trackID: Int, _ quality: String) -> String {
        "\(trackID)_\(quality.lowercased())"
    }

    /// 查缓存。`excluding` 是播放器维护的脚本黑名单：命中的条目如果
    /// 出自黑名单脚本，这条地址必然死过一次，删掉并按未命中处理——
    /// 否则换源永远绕不开同一条死链，表现就是「对着同一个音源反复换源」。
    static func lookup(
        trackID: Int, quality: String, excluding: Set<String>
    ) -> (url: URL, scriptID: String)? {
        loadIfNeeded()
        let k = key(trackID, quality)
        guard let entry = storage?[k] else { return nil }
        guard Date().timeIntervalSince(entry.savedAt) < ttl else {
            storage?[k] = nil
            return nil
        }
        if !excluding.isEmpty, excluding.contains(entry.scriptID) {
            storage?[k] = nil
            return nil
        }
        guard let url = URL(string: entry.url) else {
            storage?[k] = nil
            return nil
        }
        return (url, entry.scriptID)
    }

    static func remove(trackID: Int, quality: String) {
        loadIfNeeded()
        storage?[key(trackID, quality)] = nil
        save()
    }

    /// 清掉这首歌的全部音质条目。地址打不开时调用：哪条缓存是死的
    /// 就绝不再让它被第二次命中。
    static func removeAll(forTrackID trackID: Int) {
        loadIfNeeded()
        let prefix = "\(trackID)_"
        let dead = storage?.keys.filter { $0.hasPrefix(prefix) } ?? []
        guard !dead.isEmpty else { return }
        dead.forEach { storage?[$0] = nil }
        save()
    }

    static func store(trackID: Int, quality: String, url: URL, scriptID: String = "") {
        loadIfNeeded()
        storage?[key(trackID, quality)] = Entry(
            url: url.absoluteString, savedAt: Date(), scriptID: scriptID)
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
