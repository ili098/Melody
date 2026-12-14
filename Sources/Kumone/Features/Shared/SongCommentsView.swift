import SwiftUI

/// "查看评论" in a song's menus. Cloud uploads have no public thread.
struct SongCommentsMenuButton: View {
    let track: Track
    var showsIcons = false
    let action: () -> Void

    static func isAvailable(for track: Track) -> Bool { track.id > 0 }

    var body: some View {
        if Self.isAvailable(for: track) {
            Button(action: action) {
                if showsIcons {
                    Label("查看评论", systemImage: "text.bubble")
                } else {
                    Text("查看评论")
                }
            }
        }
    }
}

#if os(iOS)
/// A song's comments, presented as a sheet on the now-playing screen and from
/// track menus. Backed by `SongCommentsViewController` — the same controller
/// the now-playing pager embeds — so sorting, paging, floors and the share
/// card are identical in both places.
struct SongCommentsView: View {
    let track: Track

    var body: some View {
        SongCommentsController(track: track, style: .sheet)
            .ignoresSafeArea(edges: .bottom)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .accessibilityIdentifier("songCommentsSheet")
    }
}

/// Mounts one `SongCommentsViewController` in SwiftUI.
struct SongCommentsController: UIViewControllerRepresentable {
    let track: Track
    var style: SongCommentsViewController.Style = .embedded
    /// Embedded lists load their first page when this first becomes true.
    var isActive = true

    func makeUIViewController(context: Context) -> SongCommentsViewController {
        let controller = SongCommentsViewController(track: track, style: style)
        controller.isActive = isActive
        return controller
    }

    func updateUIViewController(_ controller: SongCommentsViewController, context: Context) {
        if controller.isActive != isActive { controller.isActive = isActive }
    }
}
#endif
