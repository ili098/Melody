import SwiftUI

struct LyricMatchingSettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @State private var cardDraft = ""
    @State private var cardStatus = ""

    var body: some View {
        Form {
            Section {
                Toggle("智能匹配歌词", isOn: $settings.smartLyricMatching)
                Text("自动把整行歌词换成逐字歌词。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                    ForEach(settings.lyricSourceOrder, id: \.self) { raw in
                        if let platform = LyricPlatform(rawValue: raw) {
                            platformRow(platform)
                        }
                    }
                    .onMove { source, destination in
                        var order = settings.lyricSourceOrder
                        order.move(fromOffsets: source, toOffset: destination)
                        settings.lyricSourceOrder = order
                    }
                } header: {
                    Text("平台顺序")
            } footer: {
                Text("长按拖动排序，越靠上越先用。关闭智能匹配后，只用第一个平台取歌词。")
            }

            if settings.smartLyricMatching {
                Section {
                    Toggle("优先逐字歌词", isOn: $settings.preferVerbatimLyrics)
                Text("有逐字歌词就先用逐字的。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            #if os(iOS)
            Section {
                Toggle("允许请求 Apple Music TTML 歌词", isOn: $settings.appleTTMLLyrics)
                Text("通过第三方插件扩展，本项目不提供插件，仅保留入口和运行代码，需自备插件和卡密。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Apple Music")
            }

            if settings.appleTTMLLyrics {
                Section {
                    Button {
                        LxScriptImporter.present { url in
                            importSource(at: url)
                        }
                    } label: {
                        HStack {
                            Label(
                                settings.appleTTMLSourceName.isEmpty
                                    ? "导入音源文件" : "重新导入音源文件",
                                systemImage: "square.and.arrow.down")
                            Spacer()
                            if !settings.appleTTMLSourceName.isEmpty {
                                Text(settings.appleTTMLSourceName)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if settings.appleTTMLSourceName.isEmpty {
                    } else {
                        HStack(spacing: 10) {
                            SecureField("聆澜卡密", text: $cardDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("保存") { saveCard() }
                                .disabled(
                                    cardDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                        == settings.appleTTMLCard)
                        }
                        if !cardStatus.isEmpty {
                            Text(cardStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                Toggle("拉取 AMLL TTML 歌词", isOn: $settings.onlineTTMLLyrics)
                Text("优先用 AMLL TTML 逐字歌词。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("合并平台翻译", isOn: $settings.mergeAppleTTMLTranslation)
                Text("没有翻译时，自动从其他平台补上。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #endif

            Section {
                Toggle("显示歌词来源", isOn: $settings.showsLyricSource)
                Text("在歌词页显示歌词来自哪个平台。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            cardDraft = settings.appleTTMLCard
            #if os(iOS)
            if settings.appleTTMLLyrics { AppleMusicLyrics.prewarm() }
            #endif
        }
        .navigationTitle("歌词匹配")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.editMode, .constant(.active))
        #endif
    }

    #if os(iOS)
    private func importSource(at url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            ToastCenter.shared.show("导入失败：文件不是 UTF-8 文本")
            return
        }
        guard let config = AppleMusicSourceConfig.parse(text) else {
            ToastCenter.shared.show("导入失败：不是聆澜 Apple Music 音源文件")
            return
        }
        let label = [config.name, config.version]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        settings.appleTTMLSourceName = label
        settings.appleTTMLAPIOrigin = config.apiOrigin
        ToastCenter.shared.show("已导入：\(label)")
    }

    private func saveCard() {
        let card = cardDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.appleTTMLCard = card
        guard !card.isEmpty else {
            cardStatus = "已清除卡密"
            return
        }
        cardStatus = "正在验证卡密…"
        AppleMusicLyrics.prewarm()
        let origin = settings.appleTTMLAPIOrigin
        Task { @MainActor in
            let valid = await AppleMusicLyrics.verify(card: card, apiOrigin: origin)
            guard card == settings.appleTTMLCard else { return }
            cardStatus = valid ? "卡密有效，已保存" : "已保存，但服务端未通过验证"
        }
    }
    #endif

    private func platformRow(_ platform: LyricPlatform) -> some View {
        HStack(spacing: 10) {
            Image(systemName: platform.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(platform.title)
            Spacer()
        }
    }
}
