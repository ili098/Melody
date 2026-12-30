import SwiftUI

/// Apple Music 专辑页：数据来自 amp-api 公开目录，曲目可直接点播。
struct AppleMusicAlbumView: View {
    let albumID: String

    @State private var album: AMAlbum?
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let album {
                    header(album)
                } else if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 320)
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                        .frame(minHeight: 320)
                }

                if !tracks.isEmpty {
                    TrackListView(tracks: tracks)
                        .padding(.horizontal, Theme.Layout.contentInset - 10)
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle(album?.name ?? "专辑")
        .task(id: albumID) { await load() }
    }

    private func header(_ album: AMAlbum) -> some View {
        HStack(alignment: .top, spacing: 16) {
            CachedAsyncImage(url: album.artworkURL.flatMap { URL(string: $0) })
                .frame(width: 132, height: 132)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)

            VStack(alignment: .leading, spacing: 8) {
                Text(album.name)
                    .font(.title2.weight(.bold))
                    .lineLimit(3)
                Text(album.artistName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Text("Apple Music")
                    if album.trackCount > 0 {
                        Text("· \(album.trackCount) 首")
                    }
                    if let year = album.releaseDate?.prefix(4), !year.isEmpty {
                        Text("· \(year)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Layout.contentInset)
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        let result = await AppleMusicCatalog.album(id: albumID)
        guard !Task.isCancelled else { return }
        if let result {
            album = result.0
            tracks = result.1.compactMap { AppleMusicCatalog.track(from: $0) }
        } else {
            errorMessage = "无法加载 Apple Music 专辑"
        }
        isLoading = false
    }
}

/// Apple Music 歌手页：公开目录的歌手信息、热门单曲与专辑。
struct AppleMusicArtistView: View {
    let artistID: String

    @State private var artist: AMArtist?
    @State private var tracks: [Track] = []
    @State private var albums: [AlbumSummary] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let artist {
                    header(artist)
                } else if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 320)
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                        .frame(minHeight: 320)
                }

                if !tracks.isEmpty {
                    SectionHeader(title: "热门单曲")
                        .padding(.horizontal, Theme.Layout.contentInset)
                    TrackListView(tracks: tracks)
                        .padding(.horizontal, Theme.Layout.contentInset - 10)
                }

                if !albums.isEmpty {
                    SectionHeader(title: "专辑")
                        .padding(.horizontal, Theme.Layout.contentInset)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            ForEach(albums) { album in
                                NavigationLink(value: Destination.album(album.id)) {
                                    CoverCardBody(
                                        coverURL: album.picUrl.flatMap { URL(string: $0) },
                                        title: album.name,
                                        subtitle: album.artistName)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, Theme.Layout.contentInset)
                    }
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle(artist?.name ?? "歌手")
        .task(id: artistID) { await load() }
    }

    private func header(_ artist: AMArtist) -> some View {
        VStack(spacing: 12) {
            CachedAsyncImage(url: artist.artworkURL.flatMap { URL(string: $0) })
                .frame(width: 120, height: 120)
                .clipShape(Circle())
                .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
            Text(artist.name)
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)
            Text("Apple Music")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Theme.Layout.contentInset)
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        let result = await AppleMusicCatalog.artist(id: artistID)
        guard !Task.isCancelled else { return }
        if let result {
            artist = result.0
            tracks = result.1.compactMap { AppleMusicCatalog.track(from: $0) }
            albums = result.2.compactMap { AppleMusicCatalog.albumSummary(from: $0) }
        } else {
            errorMessage = "无法加载 Apple Music 歌手"
        }
        isLoading = false
    }
}
