import SwiftUI

/// 设置 → 歌词匹配：跨平台搜词、逐字优先、来源顺序。
struct LyricMatchingSettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @State private var cardDraft = ""
    @State private var cardStatus = ""

    var body: some View {
        Form {
            Section {
                Toggle("智能匹配歌词", isOn: $settings.smartLyricMatching)
                Text("网易云只有整行歌词时，自动去 QQ 音乐、酷狗搜同一首，校验版本后再替换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if settings.smartLyricMatching {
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
                    Text("长按拖动调整，越靠上越先取词。")
                }

                Section {
                    Toggle("优先逐字歌词", isOn: $settings.preferVerbatimLyrics)
                    Text("有逐字时间轴就优先用它，即使来自顺序更靠后的平台。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // macOS 端的歌词页还没接 MelismaKit 的 TTML 解码，先不给一个
            // 按了没反应的开关。
            #if os(iOS)
            Section {
                Toggle("允许请求 Apple Music TTML 歌词", isOn: $settings.appleTTMLLyrics)
                Text("AMLL TTML 取不到时，再请求 Apple Music 的逐字/对唱 TTML；仍未命中才回落到平台匹配。")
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
                        Text("先导入聆澜 Apple Music 音源文件（.js），再填写卡密。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                } footer: {
                    Text("歌词通过聆澜服务端获取，卡密只保存在本机钥匙串；不填卡密时只尝试 Apple 公开目录歌词。")
                }
            }

            Section {
                Toggle("在线 TTML 歌词", isOn: $settings.onlineTTMLLyrics)
                Text("开启后优先取 AMLL TTML 库的逐字/对唱歌词；取不到再走 Apple Music 和平台顺序。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("合并平台翻译", isOn: $settings.mergeAppleTTMLTranslation)
                Text("TTML 没有自带翻译时，从网易云 / QQ 音乐同曲的翻译行按时间对齐补进来，最多等 6 秒；取不到就只显示原文。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #endif

            Section {
                Toggle("显示歌词来源", isOn: $settings.showsLyricSource)
                Text("在歌词页右上角和播放信息里显示当前歌词来自哪个平台。")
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
        // 和播放队列一致：不点「编辑」，长按一行抬起来就能上下拖。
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
