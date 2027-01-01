import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

///
struct LxSourcesView: View {
    @StateObject private var store = LxScriptStore.shared
    @ObservedObject private var diagnostics = PlaybackDiagnostics.shared
    @State private var importing = false
    @State private var errorMessage: String?
    @State private var showPlaybackInfo = false
    @State private var showURLImport = false
    @State private var urlText = ""
    @State private var isFetchingURL = false
    @ObservedObject private var settings = SettingsManager.shared
    @State private var checkingScripts: Set<String> = []
    @State private var isCheckMode = false
    @ObservedObject private var updateCenter = LxUpdateCenter.shared

    var body: some View {
        List {
            nowPlayingSection
            importSection
            scriptsSection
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
        #else
        .listStyle(.inset)
        #endif
        .navigationTitle("自定义音源")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #else
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [.plainText, .data],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        #endif
        #if os(iOS)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !store.scripts.isEmpty {
                    Button(isCheckMode ? "退出" : "检查更新") {
                        withAnimation(AppAnimation.standard) {
                            isCheckMode.toggle()
                        }
                        if isCheckMode {
                            showToast("点各行右侧的「更新」按钮检查更新")
                        }
                    }
                }
            }
        }
        #endif
        .sheet(isPresented: $showPlaybackInfo) {
            PlaybackInfoView()
        }
        .sheet(item: $updateCenter.pendingSettings) { pending in
            LxUpdateSheet(pending: pending)
                .presentationDetents([.medium, .large])
        }
        .alert("从 URL 导入音源", isPresented: $showURLImport) {
            TextField("", text: $urlText,
                      prompt: Text("https://example.com/source.js")
                          .foregroundStyle(.secondary.opacity(0.45)))
            Button("导入") {
                Task { await importFromURL() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("粘贴音源脚本的下载链接（.js 直链）")
        }
        .onAppear { store.load() }
    }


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
        }
    }

    private var recentTitle: String {
        guard let report = diagnostics.report else {
            return store.enabledScripts.isEmpty ? "未导入自定义音源" : "还没有播放记录"
        }
        if let failure = report.failure {
            return "上次播放失败 · \(failure)"
        }
        switch report.route {
        case .lx:
            return report.scriptName ?? "脚本"
        case .cloud:
            return "云盘 · \(qualityLabel(report.servedQuality))"
        case .official:
            if report.fallbackReason != nil {
                return "官方兜底 · \(qualityLabel(report.servedQuality))"
            }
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
        if let quality = report.servedQuality {
            parts.append(qualityLabel(quality))
        }
        if let reason = report.fallbackReason {
            parts.append("音源全部失败：\(reason)")
        }
        if let size = report.sizeText { parts.append(size) }
        if report.switchedSource { parts.append("已换源") }
        if report.degraded { parts.append("已降质") }
        return parts.joined(separator: " · ")
    }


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
                Text("音源列表")
                Spacer()
                if !store.scripts.isEmpty {
                    Text(sortHint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
            }
        }
    }

    private var emptyRow: some View {
        Label("还没有导入音源", systemImage: "square.stack.3d.up.slash")
            .font(.subheadline.weight(.semibold))
            .padding(.vertical, 6)
    }

    private var sortHint: String {
        #if os(iOS)
        return "长按拖动排序"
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
                if !script.author.isEmpty {
                    Text(script.author)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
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

            if isCheckMode {
                Button {
                    Task { await checkUpdate(script) }
                } label: {
                    HStack(spacing: 6) {
                        if checkingScripts.contains(script.id) {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 12, weight: .semibold))
                            Text("更新")
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(checkingScripts.contains(script.id))
            } else {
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
        .draggable(script.id)
        .dropDestination(for: String.self) { items, _ in
            guard let draggedID = items.first,
                  draggedID != script.id,
                  let source = store.scripts.firstIndex(where: { $0.id == draggedID }),
                  let target = store.scripts.firstIndex(where: { $0.id == script.id })
            else { return false }
            withAnimation(AppAnimation.standard) {
                store.move(from: IndexSet(integer: source),
                           to: target > source ? target + 1 : target)
            }
            return true
        } isTargeted: { _ in }
        #if os(iOS)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                delete(script)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        #else
        .contextMenu {
            Button {
                Task { await checkUpdate(script) }
            } label: {
                Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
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


    private var importSection: some View {
        Section {
            Button {
                startImport()
            } label: {
                Label("导入音源文件", systemImage: "square.and.arrow.down")
            }

            Button {
                urlText = ""
                showURLImport = true
            } label: {
                Label("从 URL 导入", systemImage: "link")
            }
            .disabled(isFetchingURL)

            Toggle("自动检查", isOn: $settings.autoCheckLxUpdates)
            Text("打开后每次冷启动将自动检查音源是否有最新版本，发现新版本会提示更新。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }


    private func checkUpdate(_ script: LxScript) async {
        checkingScripts.insert(script.id)
        defer { checkingScripts.remove(script.id) }

        if let address = store.updateURL(for: script.id),
           let url = URL(string: address),
           url.scheme == "http" || url.scheme == "https" {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 10
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    showToast("「\(script.name)」检查失败：HTTP \(http.statusCode)")
                    return
                }
                guard let raw = String(data: data, encoding: .utf8),
                      raw.contains("EVENT_NAMES") else {
                    showToast("「\(script.name)」检查失败：远端不是 LX 脚本")
                    return
                }
                let meta = LxScript.parseMeta(raw)
                guard !meta.name.isEmpty, meta.name == script.name else {
                    showToast("「\(script.name)」检查失败：更新地址指向其它音源")
                    return
                }
                if LxScript.isNewerVersion(meta.version, than: script.version) {
                    let home = meta.homepage.flatMap { URL(string: $0) }
                        ?? (url.scheme == "https" ? url : nil)
                    updateCenter.present(LxPendingUpdate(
                        scriptID: script.id,
                        scriptName: script.name,
                        localVersion: script.version,
                        remoteVersion: meta.version,
                        changelog: meta.changelog,
                        homepage: home,
                        updateURL: address,
                        raw: raw), mode: .manual)
                } else {
                    showToast("「\(script.name)」已是最新版本" + (script.version.isEmpty ? "" : " v\(script.version)"))
                }
            } catch {
                showToast("「\(script.name)」检查失败：\(error.localizedDescription)")
            }
            return
        }

        await LxPlaybackService.shared.reloadAndWarmup(scriptID: script.id, mode: .manual)
        showToast("「\(script.name)」已开始检查，若发现新版本会自动弹出提示")
    }

    private func importFromURL() async {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else {
            errorMessage = "链接格式不正确，需要 http(s) 地址"
            return
        }
        isFetchingURL = true
        defer { isFetchingURL = false }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                errorMessage = "下载失败（HTTP \(http.statusCode)）"
                return
            }
            guard let text = String(data: data, encoding: .utf8) else {
                errorMessage = "链接内容不是 UTF-8 文本"
                return
            }
            let fileName = url.lastPathComponent.isEmpty ? nil : url.lastPathComponent
            let script = try store.add(raw: text, fileName: fileName, sourceURL: trimmed)
            LxPlaybackService.shared.invalidateEngines()
            let isFirst = store.enabledScripts.first?.id == script.id
            showToast(isFirst ? "已导入并启用：\(script.name)" : "已导入：\(script.name)")
            errorMessage = nil
        } catch {
            errorMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    private func startImport() {
        #if os(iOS)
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
        ToastCenter.shared.show(text)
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
///
@MainActor
enum LxScriptImporter {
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

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true

        let delegate = Delegate(onPick: onPick)
        picker.delegate = delegate
        holder = delegate
        top.present(picker, animated: true)
    }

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
