import Foundation

///
@MainActor
enum MusicURLCache {
    private struct Entry: Codable {
        var url: String
        var savedAt: Date
        var scriptID: String = ""
    }

    private static let ttl: TimeInterval = 30 * 60
    private static let limit = 200
    private static var storage: [String: Entry]?
    private static var loaded = false

    private static func key(_ trackID: Int, _ quality: String) -> String {
        "\(trackID)_\(quality.lowercased())"
    }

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
