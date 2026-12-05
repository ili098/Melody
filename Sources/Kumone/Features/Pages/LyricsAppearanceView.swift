import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 「歌词页调整」：字号、字重、左右位置。
///
/// 预览直接摆一整页歌词页（顶栏 + 歌词 + 底部控制条），按真实屏幕比例缩放，
/// 字号的 pt、左右留白、焦点行位置都跟沉浸页用的是同一套数值，
/// 不用退出设置就能看出改完是什么样。
struct LyricsAppearanceView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        Form {
            Section("预览") {
                LyricsPagePreview(
                    fontSize: settings.lyricsFontSize,
                    fontWeight: settings.lyricsFontWeight,
                    inset: settings.lyricsHorizontalInset,
                    showTranslation: settings.showLyricsTranslation,
                    lines: previewLines,
                    focus: previewFocus,
                    translation: previewTranslation,
                    title: player.currentTrack?.name ?? "夜色渐浓",
                    artist: player.currentTrack?.artists.map(\.name).joined(separator: " / ") ?? "示例歌词",
                    artwork: player.currentTrack?.album.picUrl.flatMap(URL.init(string:))
                )
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                .listRowBackground(Color.clear)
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

            Section("字重") {
                slider(
                    value: $settings.lyricsFontWeight,
                    range: SettingsManager.lyricsFontWeightRange,
                    step: 0.05,
                    leading: "textformat.weight",
                    trailing: "bold",
                    readout: weightName
                )
            }

            Section("左右位置") {
                slider(
                    value: $settings.lyricsHorizontalInset,
                    range: SettingsManager.lyricsHorizontalInsetRange,
                    step: 1,
                    leading: "arrow.left",
                    trailing: "arrow.right",
                    readout: insetName
                )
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

    private var previewLines: [String] {
        if let lyrics = player.lyrics, !lyrics.lines.isEmpty {
            let index = player.lyricsCursor.activeIndex
                ?? lyrics.lines.firstIndex(where: { $0.time > player.progress })
                ?? 0
            let clamped = min(max(index, 0), lyrics.lines.count - 1)
            let lower = max(clamped - 3, 0)
            let upper = min(clamped + 3, lyrics.lines.count - 1)
            return lyrics.lines[lower...upper].map { $0.text.isEmpty ? " " : $0.text }
        }
        return [
            "夜色渐浓 风穿过街角",
            "我把心事 写进这首歌",
            "让每个字 都落在你耳边",
            "街灯把影子拉得很长",
            "耳机里的鼓点 刚好合拍",
            "再唱一遍 就当作告别",
            "天快亮了 我们都还没睡",
        ]
    }

    private var previewFocus: Int {
        guard let lyrics = player.lyrics, !lyrics.lines.isEmpty else { return 3 }
        let index = player.lyricsCursor.activeIndex
            ?? lyrics.lines.firstIndex(where: { $0.time > player.progress })
            ?? 0
        let clamped = min(max(index, 0), lyrics.lines.count - 1)
        return min(max(clamped - max(clamped - 3, 0), 0), 6)
    }

    private var previewTranslation: String? {
        guard settings.showLyricsTranslation,
              let lyrics = player.lyrics,
              let index = player.lyricsCursor.activeIndex ?? lyrics.lines.indices.first(where: {
                  lyrics.lines[$0].time > player.progress
              }),
              lyrics.lines.indices.contains(index)
        else { return nil }
        let text = lyrics.lines[index].translation
        return (text?.isEmpty == false) ? text : nil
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

    private var insetName: String {
        let value = Int(settings.lyricsHorizontalInset)
        if value == 0 { return "标准" }
        return value < 0 ? "向左 \(abs(value)) pt" : "留白 \(value) pt"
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

/// 一整页歌词页的等比缩略：393 × 620 的逻辑尺寸按可用宽度缩放。
///
/// 字体直接用设置里的 pt 值，左右留白也按沉浸页的
/// 「分页器 32pt + 设置值」算，所以预览里看到的多宽，实机就是多宽。
private struct LyricsPagePreview: View {
    let fontSize: Double
    let fontWeight: Double
    let inset: Double
    let showTranslation: Bool
    let lines: [String]
    let focus: Int
    let translation: String?
    let title: String
    let artist: String
    let artwork: URL?

    private let pageWidth: CGFloat = 393
    private let pageHeight: CGFloat = 620
    private let baseInset: CGFloat = 32

    var body: some View {
        Color.clear
            .aspectRatio(pageWidth / pageHeight, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let scale = proxy.size.width / pageWidth
                    page
                        .frame(width: pageWidth, height: pageHeight)
                        .scaleEffect(scale, anchor: .topLeading)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
    }

    private var page: some View {
        ZStack {
            backdrop

            VStack(spacing: 0) {
                header
                lyricsArea
                controls
            }
        }
    }

    private var backdrop: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.33, green: 0.24, blue: 0.44),
                    Color(red: 0.13, green: 0.11, blue: 0.22),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            if let artwork {
                AsyncImage(url: artwork) { image in
                    image.resizable().scaledToFill().blur(radius: 46)
                } placeholder: {
                    Color.clear
                }
                .opacity(0.42)
            }

            LinearGradient(
                colors: [.black.opacity(0.18), .black.opacity(0.44)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .clipped()
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.down")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 26, height: 26)

            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(artist)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)

            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 26, height: 26)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .frame(height: 50)
    }

    private var lyricsArea: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let focusY = height * 0.40
            let spacing = CGFloat(fontSize) * 1.52 + 12
            let width = textWidth(in: proxy.size.width)
            let centerX = baseInset + width / 2

            ZStack(alignment: .topLeading) {
                ForEach(lines.indices, id: \.self) { index in
                    let offset = index - focus
                    if abs(offset) <= 3 {
                        lyricLine(lines[index])
                            .frame(width: width)
                            .position(x: centerX, y: focusY + CGFloat(offset) * spacing)
                            .opacity(opacity(for: offset))
                            .blur(radius: offset == 0 ? 0 : 0.7)
                    }
                }

                if showTranslation, let translation {
                    Text(translation)
                        .font(.system(size: CGFloat(fontSize) * 0.52))
                        .foregroundStyle(.white.opacity(0.52))
                        .lineLimit(1)
                        .frame(width: width)
                        .position(x: centerX, y: focusY + spacing * 0.74)
                }
            }
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.10),
                        .init(color: .black, location: 0.90),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22)).frame(height: 3)
                Capsule().fill(.white.opacity(0.9)).frame(width: 118, height: 3)
                Circle().fill(.white).frame(width: 6, height: 6).offset(x: 115)
            }
            .padding(.horizontal, 26)

            HStack(spacing: 52) {
                Image(systemName: "backward.fill")
                    .font(.system(size: 22))
                Image(systemName: "pause.fill")
                    .font(.system(size: 30))
                Image(systemName: "forward.fill")
                    .font(.system(size: 22))
            }
            .foregroundStyle(.white)
        }
        .padding(.bottom, 26)
        .padding(.top, 10)
    }

    // MARK: - 计算

    /// 与沉浸页一致：正数是两侧都留白，负数只压左边、右边留两倍，
    /// 这样整块文字会真的往左移，而不是仅仅变宽。
    private func sideShift(in width: CGFloat) -> CGFloat {
        guard inset < 0 else { return 0 }
        return min(CGFloat(-inset) * 2, max(width - 120, 0))
    }

    private func textWidth(in width: CGFloat) -> CGFloat {
        let side = CGFloat(max(inset, 0))
        return max(width - (baseInset + side) * 2 - sideShift(in: width), 80)
    }

    private func opacity(for offset: Int) -> Double {
        switch abs(offset) {
        case 0: return 1
        case 1: return 0.52
        default: return 0.3
        }
    }

    private func lyricLine(_ text: String) -> some View {
        Text(text)
            .font(lyricFont(size: CGFloat(fontSize)))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func lyricFont(size: CGFloat) -> Font {
        #if os(iOS)
        let weight = UIFont.Weight(rawValue: CGFloat(fontWeight) * 0.62 - 0.04)
        return Font(UIFont.systemFont(ofSize: size, weight: weight))
        #else
        let weight = NSFont.Weight(rawValue: CGFloat(fontWeight) * 0.62 - 0.04)
        return Font(NSFont.systemFont(ofSize: size, weight: weight))
        #endif
    }
}
