import Foundation

///
/// Application Support/Kumone/lx-sources.json。
final class LxScriptStore: ObservableObject, @unchecked Sendable {
    static let shared = LxScriptStore()

    @Published private(set) var scripts: [LxScript] = []

    private var loaded = false

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("Kumone", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("lx-sources.json")
    }

    func load() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([LxScript].self, from: data)
        else { return }
        scripts = list.sorted { $0.order < $1.order }
    }

    var enabledScripts: [LxScript] {
        scripts.filter(\.enabled).sorted { $0.order < $1.order }
    }

    @discardableResult
    func add(raw: String, fileName: String? = nil, sourceURL: String? = nil) throws -> LxScript {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LxError.emptyScript }
        guard text.contains("EVENT_NAMES"), text.contains("lx") else {
            throw LxError.notLxScript
        }
        load()
        let script = LxScript.make(
            raw: text, fileName: fileName,
            order: (scripts.map(\.order).max() ?? -1) + 1, sourceURL: sourceURL)
        if let index = scripts.firstIndex(where: { $0.name == script.name }) {
            var replacement = script
            replacement.id = scripts[index].id
            replacement.order = scripts[index].order
            scripts[index] = replacement
        } else {
            for i in scripts.indices { scripts[i].order += 1 }
            var fresh = script
            fresh.order = 0
            scripts.insert(fresh, at: 0)
        }
        persist()
        return scripts.first(where: { $0.name == script.name }) ?? script
    }

    func updateURL(for id: String) -> String? {
        scripts.first(where: { $0.id == id })?.updateURL
    }

    @discardableResult
    func replace(raw: String, for id: String) throws -> LxScript? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LxError.emptyScript }
        guard text.contains("EVENT_NAMES"), text.contains("lx") else {
            throw LxError.notLxScript
        }
        load()
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return nil }
        let current = scripts[index]
        var updated = LxScript.make(raw: text, fileName: nil, order: current.order,
                                    sourceURL: current.updateURL)
        updated.id = current.id
        updated.enabled = current.enabled
        updated.order = current.order
        updated.importedAt = current.importedAt
        if updated.updateURL == nil { updated.updateURL = current.updateURL }
        scripts[index] = updated
        persist()
        return updated
    }

    func remove(id: String) {
        load()
        scripts.removeAll { $0.id == id }
        persist()
    }

    func setEnabled(_ enabled: Bool, id: String) {
        load()
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts[index].enabled = enabled
        persist()
    }

    func move(id: String, delta: Int) {
        load()
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        let target = index + delta
        guard scripts.indices.contains(target) else { return }
        scripts.swapAt(index, target)
        for i in scripts.indices { scripts[i].order = i }
        persist()
    }

    func move(from source: IndexSet, to destination: Int) {
        load()
        scripts.move(fromOffsets: source, toOffset: destination)
        for i in scripts.indices { scripts[i].order = i }
        persist()
    }

    func setAllEnabled(_ enabled: Bool) {
        load()
        for i in scripts.indices { scripts[i].enabled = enabled }
        persist()
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(scripts)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            print("[LX] 保存音源失败: \(error)")
        }
    }
}

enum LxError: LocalizedError {
    case emptyScript
    case notLxScript
    case runtimeUnavailable
    case scriptLoadFailed(String)
    case noSource
    case noURL(String)

    var errorDescription: String? {
        switch self {
        case .emptyScript: return String(localized: "脚本文件是空的")
        case .notLxScript: return String(localized: "不是 LX 音源脚本（缺少 lx / EVENT_NAMES）")
        case .runtimeUnavailable: return String(localized: "JS 运行时初始化失败")
        case .scriptLoadFailed(let reason): return String(localized: "脚本加载失败：\(reason)")
        case .noSource: return String(localized: "脚本没有声明可用音源")
        case .noURL(let reason): return String(localized: "音源没有给出播放地址\(reason.isEmpty ? "" : "：\(reason)")")
        }
    }
}
