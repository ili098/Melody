import SwiftUI

/// Links the current track metadata to its artist and album without requiring
/// the immersive presentation to own a second navigation stack.
struct NowPlayingTrackDestinationLinks: View {
    let track: Track
    let font: Font
    let color: Color
    let onOpenDestination: (Destination) -> Void

    private var artists: [ArtistRef] {
        track.artists.filter { $0.id > 0 && !$0.name.isEmpty }
    }

    var body: some View {
        HStack(spacing: 0) {
            if artists.isEmpty {
                Text(track.artistNames)
            } else if artists.count == 1, let only = artists.first {
                // 单歌手：点击直接进主页。
                Button {
                    onOpenDestination(.artist(only.id))
                } label: {
                    Text(only.name)
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开歌手：\(only.name)")
            } else {
                // 多歌手：整段名字变成一个入口，点击弹出选择菜单，
                // 用户自己挑去哪一位的歌手主页——多位合作曲里直接点
                // 名字容易点错人，尤其名字被单行截断时。
                Menu {
                    ForEach(artists, id: \.id) { artist in
                        Button(artist.name) {
                            onOpenDestination(.artist(artist.id))
                        }
                    }
                } label: {
                    Text(track.artistNames)
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel("选择歌手主页：\(track.artistNames)")
            }

            if track.album.id > 0, !track.album.name.isEmpty {
                if !track.artistNames.isEmpty {
                    Text(" — ")
                }
                Button {
                    onOpenDestination(.album(track.album.id))
                } label: {
                    Text(track.album.name)
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开专辑：\(track.album.name)")
            }
        }
        .font(font)
        .foregroundStyle(color)
        .lineLimit(1)
        .accessibilityElement(children: .contain)
    }
}
