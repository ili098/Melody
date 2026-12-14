import Foundation

/// 「缓存管理」页要显示歌名 / 歌手，但 `EngineAudioCache` 的文件名里只有
/// trackID。播过的整首曲目在这里留一份完整 `Track`（Codable），页面据此
/// 列出名字并直接播放；缓存删完后条目会被 `prune` 裁掉。
///
/// 只在主线程读写：一次切歌写一份几 KB 的 JSON，量级和设置页写偏好一样。
@MainActor
final class PlaybackCacheCatalog {
    static let shared = PlaybackCacheCatalog()

    private var tracks: [Int: Track] = [:]
    private var loaded = false
    private let fileURL: URL

    init(directory: URL? = nil) {
        let base = directory ?? KumoneDirectories.applicationSupport("PlaybackCache")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("tracks.json")
    }

    /// 记下这首歌（同一份内容不重复写盘）。
    func note(_ track: Track) {
        loadIfNeeded()
        guard tracks[track.id] != track else { return }
        tracks[track.id] = track
        persist()
    }

    func track(id: Int) -> Track? {
        loadIfNeeded()
        return tracks[id]
    }

    func tracks(ids: some Sequence<Int>) -> [Int: Track] {
        loadIfNeeded()
        var found: [Int: Track] = [:]
        for id in ids { found[id] = tracks[id] }
        return found
    }

    /// 只留下还有缓存文件的歌，避免目录无限长大。
    func prune(keeping ids: Set<Int>) {
        loadIfNeeded()
        let filtered = tracks.filter { ids.contains($0.key) }
        guard filtered.count != tracks.count else { return }
        tracks = filtered
        persist()
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([Int: Track].self, from: data) else { return }
        tracks = decoded
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(tracks) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
