import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

/// 「LX 音源」管理页。
///
/// 播放时按列表从上到下依次尝试；每个脚本内部再按偏好音质逐档下降。
/// 顶部的「当前播放」卡片直接给出最近一次解析的实际音源、音质与文件大小。
struct LxSourcesView: View {
    @StateObject private var store = LxScriptStore.shared
    @ObservedObject private var diagnostics = PlaybackDiagnostics.shared
    @State private var importing = false
    @State private var errorMessage: String?
    @State private var toast: String?
    @State private var showPlaybackInfo = false
    #if os(iOS)
    // EditMode 在 macOS 上不可用；macOS 的 List 行本来就能直接拖动，
    // 只有 iOS 需要显式进入编辑模式才出现拖动把手。
    @State private var editMode: EditMode = .inactive
    #endif

    /// iOS：是否处于拖动排序模式。macOS 始终可以直接拖。
    private var isSorting: Bool {
        #if os(iOS)
        return editMode == .active
        #else
        return false
        #endif
    }

    var body: some View {
        List {
            nowPlayingSection
            scriptsSection
            importSection
            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .environment(\.editMode, $editMode)
        #else
        .listStyle(.inset)
        #endif
        .navigationTitle("LX 音源")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #else
        .fileImporter(
            isPresented: $importing,
            // `UTType.javascript` 在 macOS 的 UniformTypeIdentifiers 里也不存在，
            // 用纯文本 + 任意文件，选完再按内容校验。
            allowedContentTypes: [.plainText, .data],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        #endif
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if !store.scripts.isEmpty {
                    Button(isSorting ? "完成" : "排序") {
                        withAnimation(AppAnimation.standard) {
                            editMode = isSorting ? .inactive : .active
                        }
                    }
                }
            }
        }
        #endif
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: $showPlaybackInfo) {
            PlaybackInfoView()
        }
        .onAppear { store.load() }
        #if os(iOS)
        .onChange(of: store.scripts.count) { count in
            if count == 0 { editMode = .inactive }
        }
        #endif
    }

    // MARK: - 当前播放

    private var nowPlayingSection: some View {
        Section {
            Button {
                showPlaybackInfo = true
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Theme.accent.opacity(0.14))
                            .frame(width: 38, height: 38)
                        Image(systemName: "waveform.badge.magnifyingglass")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(recentTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(recentDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } header: {
            Text("当前播放")
        } footer: {
            Text("点开可看实际音质、文件大小和完整解析记录；换源与降质也会在这里提示。")
        }
    }

    private var recentTitle: String {
        guard let report = diagnostics.report else {
            return store.enabledScripts.isEmpty ? "未导入 LX 音源" : "还没有播放记录"
        }
        if let failure = report.failure {
            return "上次播放失败 · \(failure)"
        }
        switch report.route {
        case .lx:
            return "LX · \(report.scriptName ?? "脚本") · \(qualityLabel(report.servedQuality))"
        case .cloud:
            return "云盘 · \(qualityLabel(report.servedQuality))"
        case .official:
            return "官方音源 · \(qualityLabel(report.servedQuality))"
        case .cache:
            return "本地缓存 · \(qualityLabel(report.servedQuality))"
        case .download:
            return "本地文件 · \(qualityLabel(report.servedQuality))"
        }
    }

    private var recentDetail: String {
        guard let report = diagnostics.report else {
            return store.enabledScripts.isEmpty
                ? "所有歌曲走官方接口；导入脚本后非云盘歌曲优先走 LX"
                : "播放一首歌后，这里会显示实际音源、音质和文件大小"
        }
        var parts: [String] = [report.title]
        if let size = report.sizeText { parts.append(size) }
        if report.switchedSource { parts.append("已换源") }
        if report.degraded { parts.append("已降质") }
        return parts.joined(separator: " · ")
    }

    // MARK: - 音源链

    private var scriptsSection: some View {
        Section {
            if store.scripts.isEmpty {
                emptyRow
            } else {
                ForEach(store.scripts) { script in
                    row(script)
                }
                .onMove { source, destination in
                    store.move(from: source, to: destination)
                }
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text("音源链")
                Spacer()
                if !store.scripts.isEmpty {
                    Text(sortHint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
            }
        } footer: {
            Text("播放时从第 1 个已启用的脚本开始，取不到地址就换下一个；同一个脚本内按偏好音质逐档下降。脚本只在本机运行，不会上传。")
        }
    }

    private var emptyRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("还没有导入音源", systemImage: "square.stack.3d.up.slash")
                .font(.subheadline.weight(.semibold))
            Text("点下面的「导入音源文件」选择 LX Music 的自定义源脚本（.js）。导入后，非云盘歌曲优先走 LX 音源，云盘仍用官方地址。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    private var sortHint: String {
        #if os(iOS)
        return isSorting ? "拖右侧把手调顺序" : "点右上角「排序」可拖动"
        #else
        return "直接拖动一行排序"
        #endif
    }

    @ViewBuilder
    private func row(_ script: LxScript) -> some View {
        let priority = store.enabledScripts.firstIndex(where: { $0.id == script.id }).map { $0 + 1 }

        HStack(spacing: 12) {
            priorityBadge(priority)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(script.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if priority == 1 {
                        badge("优先", color: Theme.accent)
                    }
                    if !script.enabled {
                        badge("已停用", color: .secondary)
                    }
                }
                if !script.desc.isEmpty {
                    Text(script.desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    if !script.author.isEmpty {
                        Text(script.author)
                    }
                    if !script.version.isEmpty {
                        Text("v\(script.version)")
                    }
                    if script.enabled, let priority {
                        Text("第 \(priority) 顺位")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 4)

            if !isSorting {
                Toggle("", isOn: Binding(
                    get: { script.enabled },
                    set: { value in
                        store.setEnabled(value, id: script.id)
                        LxPlaybackService.shared.invalidateEngines()
                    }
                ))
                .labelsHidden()
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        #if os(iOS)
        // iOS 上完全不放 contextMenu：长按是拖动排序的入口，多一个菜单
        // 只会让两边打架。启停走左滑，删除走右滑。
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                delete(script)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                store.setEnabled(!script.enabled, id: script.id)
                LxPlaybackService.shared.invalidateEngines()
            } label: {
                Label(script.enabled ? "停用" : "启用",
                      systemImage: script.enabled ? "pause.circle" : "play.circle")
            }
            .tint(script.enabled ? .orange : Theme.accent)
        }
        #else
        .contextMenu {
            Button {
                store.setEnabled(!script.enabled, id: script.id)
                LxPlaybackService.shared.invalidateEngines()
            } label: {
                Label(script.enabled ? "停用" : "启用",
                      systemImage: script.enabled ? "pause.circle" : "play.circle")
            }
            Divider()
            Button(role: .destructive) {
                delete(script)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        #endif
    }

    private func priorityBadge(_ priority: Int?) -> some View {
        ZStack {
            Circle()
                .fill(priority == 1 ? Theme.accent : Color.secondary.opacity(0.14))
            if let priority {
                Text("\(priority)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(priority == 1 ? Color.white : Color.secondary)
            } else {
                Image(systemName: "pause.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 28, height: 28)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }

    // MARK: - 导入

    private var importSection: some View {
        Section {
            Button {
                startImport()
            } label: {
                Label("导入音源文件", systemImage: "square.and.arrow.down")
            }

            if !store.scripts.isEmpty {
                let allEnabled = store.scripts.allSatisfy(\.enabled)
                Button {
                    store.setAllEnabled(!allEnabled)
                    LxPlaybackService.shared.invalidateEngines()
                } label: {
                    Label(allEnabled ? "全部停用" : "全部启用",
                          systemImage: allEnabled ? "pause.circle" : "play.circle")
                }
            }
        } footer: {
            Text("支持 LX Music 的自定义源脚本。同名脚本再次导入会覆盖原脚本，并保留它在音源链里的位置。")
        }
    }

    private func startImport() {
        #if os(iOS)
        // 设置页本身就是一个 sheet，SwiftUI 的 .fileImporter 挂在
        // NavigationStack 子页里不会弹出，这里直接用 UIKit 选择器。
        LxScriptImporter.present { url in
            importFile(at: url)
        }
        #else
        importing = true
        #endif
    }

    private func delete(_ script: LxScript) {
        store.remove(id: script.id)
        LxPlaybackService.shared.unload(scriptID: script.id)
        showToast("已删除：\(script.name)")
    }

    #if os(macOS)
    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            importFile(at: url)
        }
    }
    #endif

    private func importFile(at url: URL) {
        errorMessage = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else {
                errorMessage = "文件不是 UTF-8 文本"
                return
            }
            let script = try store.add(raw: text, fileName: url.lastPathComponent)
            LxPlaybackService.shared.invalidateEngines()
            let isFirst = store.enabledScripts.first?.id == script.id
            showToast(isFirst ? "已导入：\(script.name)（第 1 顺位）" : "已导入：\(script.name)")
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if toast == text { toast = nil }
        }
    }

    private func qualityLabel(_ quality: String?) -> String {
        switch quality?.lowercased() {
        case nil, "": return "未知音质"
        case "standard", "128k": return "128k"
        case "higher", "192k": return "192k"
        case "exhigh", "320k": return "320k"
        case "lossless", "flac": return "FLAC"
        case "hires", "flac24bit": return "FLAC 24bit"
        case "jymaster", "master": return "母带"
        case "sky": return "沉浸环绕"
        default: return quality ?? "未知音质"
        }
    }
}

#if os(iOS)
/// 用 UIKit 的文件选择器直接 present。
///
/// 设置页本身是 sheet，`.fileImporter` 挂在其 NavigationStack 子页上时
/// 不会弹出（iOS 18 的嵌套呈现限制），所以这里绕过 SwiftUI 的呈现层。
@MainActor
private enum LxScriptImporter {
    static func present(onPick: @escaping (URL) -> Void) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
        else { return }
        let window = scene.keyWindow ?? scene.windows.first
        guard var top = window?.rootViewController else { return }
        while let presented = top.presentedViewController {
            top = presented
        }

        // `.item` 而不是 `.javascript`：文件 App 里 .js 的类型标识并不统一，
        // 限得太死会把脚本显示成灰色不可选。
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true

        let delegate = Delegate(onPick: onPick)
        picker.delegate = delegate
        holder = delegate
        top.present(picker, animated: true)
    }

    /// UIDocumentPickerViewController 的 delegate 是 weak，得自己拿住。
    private static var holder: Delegate?

    private final class Delegate: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            MainActor.assumeIsolated {
                onPick(url)
                LxScriptImporter.holder = nil
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            MainActor.assumeIsolated {
                LxScriptImporter.holder = nil
            }
        }
    }
}
#endif
