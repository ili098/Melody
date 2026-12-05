import SwiftUI

/// 「歌词页调整」：字号、字重、左右留白，改一下就能在预览里看到。
///
/// 预览优先用正在播放的歌词（当前行 + 前后各一行），没在播放时用示例词，
/// 这样不用退出设置页就能调到满意为止。
struct LyricsAppearanceView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        Form {
            Section {
                preview
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } header: {
                Text("预览")
            } footer: {
                Text(player.lyrics == nil
                     ? "用示例歌词预览；播放中会直接显示当前歌曲的歌词。"
                     : "正在预览《\(player.currentTrack?.name ?? "")》的歌词。")
            }

            Section("字号") {
                slider(
                    value: $settings.lyricsFontSize,
                    range: SettingsManager.lyricsFontSizeRange,
                    step: 1,
                    leading: "textformat.size.smaller",
                    trailing: "textformat.size.larger",
                    readout: "\(Int(settings.lyricsFontSize)) pt"
                )
            }

            Section {
                slider(
                    value: $settings.lyricsFontWeight,
                    range: SettingsManager.lyricsFontWeightRange,
                    step: 0.05,
                    leading: "textformat.weight",
                    trailing: "bold",
                    readout: weightName
                )
            } header: {
                Text("字重")
            } footer: {
                Text("越粗越像「重低音」；长句多、屏幕小时调细一点更耐看。")
            }

            Section {
                slider(
                    value: $settings.lyricsHorizontalInset,
                    range: SettingsManager.lyricsHorizontalInsetRange,
                    step: 1,
                    leading: "arrow.left.and.right",
                    trailing: "arrow.right.and.line.vertical.and.arrow.left",
                    readout: "\(Int(settings.lyricsHorizontalInset)) pt"
                )
            } header: {
                Text("左右位置")
            } footer: {
                Text("数值越大，歌词两侧留白越多、整行越窄。")
            }

            Section {
                Button("恢复默认") {
                    settings.lyricsFontSize = 27
                    settings.lyricsFontWeight = 0.6
                    settings.lyricsHorizontalInset = 0
                }
            }
        }
        .navigationTitle("歌词页调整")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: - 预览

    private var preview: some View {
        VStack(spacing: 12) {
            ForEach(Array(previewLines.enumerated()), id: \.offset) { index, text in
                let focused = index == 1
                Text(text)
                    .font(.system(
                        size: focused ? settings.lyricsFontSize : settings.lyricsFontSize * 0.86,
                        weight: focused ? fontWeight : .medium
                    ))
                    .foregroundStyle(.white.opacity(focused ? 1 : 0.42))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .padding(.horizontal, settings.lyricsHorizontalInset)
        .background {
            LinearGradient(
                colors: [Color(red: 0.28, green: 0.20, blue: 0.38),
                         Color(red: 0.16, green: 0.12, blue: 0.26)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var previewLines: [String] {
        if let lyrics = player.lyrics, !lyrics.lines.isEmpty {
            let index = player.lyricsCursor.activeIndex
                ?? lyrics.lines.firstIndex(where: { $0.time > player.progress })
                ?? 0
            let clamped = min(max(index, 0), lyrics.lines.count - 1)
            let lower = max(clamped - 1, 0)
            let upper = min(clamped + 1, lyrics.lines.count - 1)
            return [
                lyrics.lines[lower].text,
                lyrics.lines[clamped].text,
                lyrics.lines[upper].text,
            ].map { $0.isEmpty ? " " : $0 }
        }
        return [
            "夜色渐浓 风穿过街角",
            "我把心事 写进这首歌",
            "让每个字 都落在你耳边",
        ]
    }

    private var fontWeight: Font.Weight {
        switch settings.lyricsFontWeight {
        case ..<0.2: return .regular
        case ..<0.45: return .medium
        case ..<0.7: return .semibold
        case ..<0.9: return .bold
        default: return .heavy
        }
    }

    private var weightName: String {
        switch settings.lyricsFontWeight {
        case ..<0.2: return "常规"
        case ..<0.45: return "中等"
        case ..<0.7: return "半粗"
        case ..<0.9: return "粗体"
        default: return "特粗"
        }
    }

    private func slider(
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        leading: String,
        trailing: String,
        readout: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: leading)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: value, in: range, step: step)
                Image(systemName: trailing)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(readout)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
