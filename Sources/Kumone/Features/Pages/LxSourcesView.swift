import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

/// 「LX 音源」管理页：导入脚本、启用/停用、排序、删除。
///
/// 播放时按这里的顺序依次尝试；一个脚本取不到地址就自动换下一个。
struct LxSourcesView: View {
    @StateObject private var store = LxScriptStore.shared
    @State private var importing = false
    @State private var errorMessage: String?
    @State private var toast: String?

    var body: some View {
        Form {
            Section {
                if store.scripts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("还没有导入音源")
                            .font(.body.weight(.semibold))
                        Text("选择一个 LX 音源脚本（.js）。播放时优先走它；云盘歌曲仍用官方地址。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(store.scripts) { script in
                        row(script)
                    }
                }
            } header: {
                Text("已导入")
            } footer: {
                Text("脚本只在本机解析，不会上传。启用多个时按从上到下的顺序换源。")
            }

            Section {
                Button {
                    #if os(iOS)
                    // 设置页本身就是一个 sheet，SwiftUI 的 .fileImporter 挂在
                    // NavigationStack 子页里不会弹出，这里直接用 UIKit 选择器。
                    LxScriptImporter.present { url in
                        importFile(at: url)
                    }
                    #else
                    importing = true
                    #endif
                } label: {
                    Label("导入音源文件", systemImage: "square.and.arrow.down")
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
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
        .onAppear { store.load() }
    }

    @ViewBuilder
    private func row(_ script: LxScript) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(script.name)
                        .font(.body.weight(.semibold))
                    if !script.version.isEmpty {
                        Text("v\(script.version)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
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
                    Text(script.enabled ? "已启用" : "已停用")
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { script.enabled },
                set: { value in
                    store.setEnabled(value, id: script.id)
                    LxPlaybackService.shared.invalidateEngines()
                }
            ))
            .labelsHidden()
        }
        #if os(iOS)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                store.remove(id: script.id)
                LxPlaybackService.shared.unload(scriptID: script.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        #endif
        .contextMenu {
            Button {
                store.move(id: script.id, delta: -1)
            } label: {
                Label("上移", systemImage: "arrow.up")
            }
            Button {
                store.move(id: script.id, delta: 1)
            } label: {
                Label("下移", systemImage: "arrow.down")
            }
            Divider()
            Button(role: .destructive) {
                store.remove(id: script.id)
                LxPlaybackService.shared.unload(scriptID: script.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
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
            showToast("已导入：\(script.name)")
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
