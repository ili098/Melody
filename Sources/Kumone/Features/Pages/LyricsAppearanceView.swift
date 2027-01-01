import SwiftUI

///
struct LyricsAppearanceView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var player: PlayerService
    @State private var showFullPreview = false

    var body: some View {
        Form {
            Section {
                Button {
                    showFullPreview = true
                } label: {
                    LyricsPageCanvas(
                        fontSize: settings.lyricsFontSize,
                        fontWeight: settings.lyricsFontWeight,
                        horizontalInset: SettingsManager.lyricsHorizontalInset,
                        showTranslation: settings.showLyricsTranslation,
                        lines: previewLines,
                        focus: previewFocus,
                        translation: previewTranslation,
                        title: player.currentTrack?.name ?? "未在播放",
                        artist: player.currentTrack?.artists.map(\.name).joined(separator: " / ") ?? "",
                        artwork: player.currentTrack?.album.picUrl.flatMap(URL.init(string:))
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 460)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        Label("全屏", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.42), in: Capsule())
                            .foregroundStyle(.white)
                            .padding(10)
                    }
                }
                .buttonStyle(.plain)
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
                    readout: lyricsWeightName(settings.lyricsFontWeight)
                )
            }

            if settings.nowPlayingMode == .immersive {
                Section {
                    Toggle("控制栏自动隐藏", isOn: $settings.autoHideImmersiveControls)
                    Toggle("底部唤醒提示", isOn: $settings.showsChromeWakeHint)
                    Text("控制栏收起后，歌词底部会浮出 3 秒「轻点此处显示控制栏」呼吸提示；关掉只隐藏提示，那块区域始终可以点击唤出控制栏。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("恢复默认") {
                    settings.lyricsFontSize = 32
                    settings.lyricsFontWeight = 0.8
                }
            }
        }
        .navigationTitle("播放页功能")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showFullPreview) {
            LyricsFullPreview(
                lines: previewLines,
                focus: previewFocus,
                translation: previewTranslation,
                title: player.currentTrack?.name ?? "未在播放",
                artist: player.currentTrack?.artists.map(\.name).joined(separator: " / ") ?? "",
                artwork: player.currentTrack?.album.picUrl.flatMap(URL.init(string:))
            )
            .environmentObject(settings)
        }
        #else
        .sheet(isPresented: $showFullPreview) {
            LyricsFullPreview(
                lines: previewLines,
                focus: previewFocus,
                translation: previewTranslation,
                title: player.currentTrack?.name ?? "未在播放",
                artist: player.currentTrack?.artists.map(\.name).joined(separator: " / ") ?? "",
                artwork: player.currentTrack?.album.picUrl.flatMap(URL.init(string:))
            )
            .environmentObject(settings)
            .frame(minWidth: 480, minHeight: 760)
        }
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
        return []
    }

    private var previewFocus: Int {
        guard let lyrics = player.lyrics, !lyrics.lines.isEmpty else { return 0 }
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


private struct LyricsFullPreview: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: SettingsManager

    let lines: [String]
    let focus: Int
    let translation: String?
    let title: String
    let artist: String
    let artwork: URL?

    @State private var showPanel = true

    var body: some View {
        ZStack(alignment: .bottom) {
            LyricsPageCanvas(
                fontSize: settings.lyricsFontSize,
                fontWeight: settings.lyricsFontWeight,
                horizontalInset: SettingsManager.lyricsHorizontalInset,
                showTranslation: settings.showLyricsTranslation,
                lines: lines,
                focus: focus,
                translation: translation,
                title: title,
                artist: artist,
                artwork: artwork
            )
            .ignoresSafeArea()

            if showPanel {
                panel
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(Color.black)
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.black.opacity(0.4), in: Circle())
            }
            .padding(.top, 16)
            .padding(.trailing, 16)
        }
        .overlay(alignment: .bottomTrailing) {
            if !showPanel {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                        showPanel = true
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.4), in: Circle())
                }
                .padding(18)
            }
        }
        #if os(iOS)
        .statusBarHidden()
        #endif
    }

    private var panel: some View {
        VStack(spacing: 14) {
            HStack {
                Text("播放页功能")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                        showPanel = false
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 28, height: 28)
                }
            }

            VStack(spacing: 4) {
                HStack {
                    Text("字号")
                    Spacer()
                    Text("\(Int(settings.lyricsFontSize)) pt")
                        .foregroundStyle(.white.opacity(0.6))
                        .monospacedDigit()
                }
                .font(.caption)
                Slider(
                    value: $settings.lyricsFontSize,
                    in: SettingsManager.lyricsFontSizeRange,
                    step: 1
                )
                .tint(.white)
            }

            VStack(spacing: 4) {
                HStack {
                    Text("字重")
                    Spacer()
                    Text(lyricsWeightName(settings.lyricsFontWeight))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .font(.caption)
                Slider(
                    value: $settings.lyricsFontWeight,
                    in: SettingsManager.lyricsFontWeightRange,
                    step: 0.05
                )
                .tint(.white)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 28)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

}

///
private struct LyricsPageCanvas: View {
    let fontSize: Double
    let fontWeight: Double
    let horizontalInset: Double
    let showTranslation: Bool
    let lines: [String]
    let focus: Int
    let translation: String?
    let title: String
    let artist: String
    let artwork: URL?

    private let baseInset: CGFloat = 32

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                backdrop

                VStack(spacing: 0) {
                    header
                    lyricsArea(width: proxy.size.width, height: proxy.size.height)
                    controls
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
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

    private func lyricsArea(width: CGFloat, height: CGFloat) -> some View {
        let available = max(height - 50 - 132, 200)
        let focusY = available * 0.40
        let lineHeight = CGFloat(fontSize) * 1.30
        let gap = CGFloat(fontSize) * 0.40 + 6
        let step = lineHeight + gap
        let shift = CGFloat(horizontalInset)
        let side = max(shift, 0)
        let textWidth = max(width - (baseInset + side) * 2, 120)
        let shiftX = min(shift, 0)

        let visible = lines.indices
            .filter { abs($0 - focus) <= 3 }
            .map { index in
                PreviewLine(id: index, text: lines[index], offset: index - focus)
            }
        let top = focusY - 3 * step - lineHeight / 2

        return ZStack(alignment: .top) {
            if visible.isEmpty {
                Text("暂无歌词")
                    .font(.system(size: CGFloat(fontSize) * 0.6))
                    .foregroundStyle(.white.opacity(0.35))
                    .frame(width: textWidth, height: available)
            } else {
                VStack(spacing: gap) {
                    ForEach(visible) { item in
                        lyricLine(item.text)
                            .frame(width: textWidth)
                            .opacity(opacity(for: item.offset))
                            .blur(radius: item.offset == 0 ? 0 : 0.6)
                    }
                }
                .frame(width: textWidth)
                .offset(x: shiftX, y: top)
            }
        }
        .frame(width: width, height: available, alignment: .top)
        .clipped()
        .overlay(alignment: .bottom) {
            if showTranslation, let translation, !translation.isEmpty {
                Text(translation)
                    .font(.system(size: CGFloat(fontSize) * 0.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .frame(width: textWidth)
                    .padding(.bottom, 4)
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
        .frame(height: 132)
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
        let css = max(100, min(900, fontWeight * 500 + 400))
        let weight: Font.Weight
        switch css {
        case ..<150: weight = .ultraLight
        case ..<250: weight = .thin
        case ..<350: weight = .light
        case ..<450: weight = .regular
        case ..<550: weight = .medium
        case ..<650: weight = .semibold
        case ..<750: weight = .bold
        case ..<850: weight = .heavy
        default: weight = .black
        }
        return .system(size: size, weight: weight)
    }
}

private struct PreviewLine: Identifiable {
    let id: Int
    let text: String
    let offset: Int
}

private func lyricsWeightName(_ value: Double) -> String {
    switch value {
    case ..<0.12: return "常规"
    case ..<0.3: return "中等"
    case ..<0.5: return "半粗"
    case ..<0.7: return "粗体"
    case ..<0.86: return "特粗"
    default: return "极粗"
    }
}
