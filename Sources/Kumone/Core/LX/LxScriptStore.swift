import Foundation

/// LX 音源脚本的本地存储。
///
/// 脚本原文可能几十上百 KB，放 UserDefaults 不合适，统一写进
/// Application Support/Kumone/lx-sources.json。
/// 所有读写都发生在主线程（设置页 / 播放调度），因此不额外标注隔离，
/// 这样 SwiftUI 的 `@StateObject` 属性初始化器也能直接拿到单例。
final class LxScriptStore: ObservableObject, @unchecked Sendable {
    static let shared = LxScriptStore()

    @Published private(set) var scripts: [LxScript] = []

    /// 脚本运行时上报的更新提示（lx 标准 showUpdateAlert 事件）。
    /// 设置页监听并消费（置 nil）。
    @Published var scriptUpdateReport: LxScriptUpdateReport?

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

    /// 已启用、按用户排序的脚本。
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
        // 同名脚本覆盖，跟 LX 桌面版一致：保留它原来的 id 和顺位。
        if let index = scripts.firstIndex(where: { $0.name == script.name }) {
            var replacement = script
            replacement.id = scripts[index].id
            replacement.order = scripts[index].order
            scripts[index] = replacement
        } else {
            // 新导入的排到最前：用户刚选它，多半就是想先用它。
            // 排在队尾再让人自己去翻排序，是「导入了却不知道有没有生效」的来源。
            for i in scripts.indices { scripts[i].order += 1 }
            var fresh = script
            fresh.order = 0
            scripts.insert(fresh, at: 0)
        }
        persist()
        // 同名覆盖时 store 里保留的是旧 id，返回列表里的那一份，
        // 调用方拿到的 id 才和界面/音源链一致。
        return scripts.first(where: { $0.name == script.name }) ?? script
    }

    /// 音源脚本的更新地址：头部 `@updateUrl` 注释优先，其次导入时的链接。
    func updateURL(for id: String) -> String? {
        scripts.first(where: { $0.id == id })?.updateURL
    }

    /// 用远端新脚本原地替换：保留 id / 启用态 / 顺位 / 导入时间。
    /// 远端没有 `@updateUrl` 时沿用原地址，避免更新一次就丢了检查入口。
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

    /// 列表拖拽排序（`ForEach.onMove`）。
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
