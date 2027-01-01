import Foundation

///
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
