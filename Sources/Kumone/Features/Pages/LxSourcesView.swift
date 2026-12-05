import SwiftUI
import UniformTypeIdentifiers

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
                    importing = true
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
        #endif
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: importTypes,
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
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

    /// `.javascript` 只有 macOS 的 UTType 才有，iOS 上没有；
    /// 这里用扩展名推导，取不到就退回「纯文本 + 任意文件」。
    private var importTypes: [UTType] {
        var types: [UTType] = [.plainText, .data]
        if let js = UTType(filenameExtension: "js") {
            types.insert(js, at: 0)
        }
        return types
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        errorMessage = nil
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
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
    }

    private func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if toast == text { toast = nil }
        }
    }
}
