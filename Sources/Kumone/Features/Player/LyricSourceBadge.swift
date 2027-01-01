import SwiftUI

struct LyricSourceBadge: View {
    @ObservedObject private var player = PlayerService.shared
    @ObservedObject private var settings = SettingsManager.shared

    var body: some View {
        if settings.showsLyricSource,
           player.lyricsPhase == .loaded,
           let origin = player.lyricOrigin,
           let lyrics = player.lyrics,
           !lyrics.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: origin.platform?.symbol ?? "text.quote")
                    .font(.system(size: 9, weight: .semibold))
                Text(origin.displayText)
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white.opacity(0.55))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.24), in: Capsule())
            .allowsHitTesting(false)
            .accessibilityLabel("歌词来源 \(origin.displayText)")
        }
    }
}
