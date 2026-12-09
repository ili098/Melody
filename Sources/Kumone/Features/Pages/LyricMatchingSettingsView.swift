import SwiftUI

/// 设置 → 歌词匹配：跨平台搜词、逐字优先、来源顺序。
struct LyricMatchingSettingsView: View {
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        Form {
            Section {
                Toggle("智能匹配歌词", isOn: $settings.smartLyricMatching)
                Text("网易云只有整行歌词时，自动去 QQ 音乐、酷狗搜同一首，校验版本后再替换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if settings.smartLyricMatching {
                Section("平台顺序") {
                    ForEach(settings.lyricSourceOrder, id: \.self) { raw in
                        if let platform = LyricPlatform(rawValue: raw) {
                            platformRow(platform, raw: raw)
                        }
                    }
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
                Toggle("在线 TTML 歌词", isOn: $settings.onlineTTMLLyrics)
                Text("平台逐字先显示，后台再从 AMLL TTML 库取一份带对唱、和声的版本，校验通过才替换；没有条目就保持原样。")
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
        .navigationTitle("歌词匹配")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func platformRow(_ platform: LyricPlatform, raw: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: platform.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(platform.title)
            Spacer()
            Button {
                move(raw, by: -1)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 24)
            }
            .buttonStyle(.borderless)
            .disabled(settings.lyricSourceOrder.first == raw)
            Button {
                move(raw, by: 1)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 24)
            }
            .buttonStyle(.borderless)
            .disabled(settings.lyricSourceOrder.last == raw)
        }
    }

    private func move(_ raw: String, by offset: Int) {
        var order = settings.lyricSourceOrder
        guard let index = order.firstIndex(of: raw) else { return }
        let target = index + offset
        guard order.indices.contains(target) else { return }
        order.swapAt(index, target)
        settings.lyricSourceOrder = order
    }
}
