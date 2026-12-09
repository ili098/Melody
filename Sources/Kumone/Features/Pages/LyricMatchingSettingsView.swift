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
                Section {
                    Picker("歌词来源偏好", selection: $settings.lyricSourcePreference) {
                        ForEach(LyricSourcePreference.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    Text("听欧美、日语这类网易云词库薄弱的歌时，选对应平台可直接用它的逐字歌词（不做比对）；默认智能匹配会先校验再替换。")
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
        // 和播放队列一致：不点「编辑」，长按一行抬起来就能上下拖。
        .environment(\.editMode, .constant(.active))
        #endif
    }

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
