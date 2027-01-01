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
/// the regular layout's column embeds — so sorting, paging and floors are
/// identical in both places.
struct SongCommentsView: View {
    let track: Track
    var scheme: ColorScheme? = nil

    @State private var floorTarget: CommentFloorTarget?

    var body: some View {
        SongCommentsController(track: track, style: .sheet, scheme: scheme) { target in
            floorTarget = target
        }
        .ignoresSafeArea(edges: .bottom)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .preferredColorScheme(scheme)
        .accessibilityIdentifier("songCommentsSheet")
        .sheet(item: $floorTarget) { target in
            SongCommentFloorView(track: track, target: target, scheme: scheme)
        }
    }
}

private struct SongCommentFloorView: View {
    let track: Track
    let target: CommentFloorTarget
    var scheme: ColorScheme? = nil

    var body: some View {
        CommentFloorController(track: track, target: target, scheme: scheme)
            .ignoresSafeArea(edges: .bottom)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationContentInteraction(.scrolls)
            .preferredColorScheme(scheme)
    }
}

private struct CommentFloorController: UIViewControllerRepresentable {
    let track: Track
    let target: CommentFloorTarget
    var scheme: ColorScheme? = nil

    func makeUIViewController(context: Context) -> CommentFloorViewController {
        let controller = CommentFloorViewController(track: track, threadID: target.threadID, parent: target.parent)
        apply(scheme, to: controller)
        return controller
    }

    func updateUIViewController(_ controller: CommentFloorViewController, context: Context) {
        apply(scheme, to: controller)
    }

    private func apply(_ scheme: ColorScheme?, to controller: UIViewController) {
        switch scheme {
        case .dark?: controller.overrideUserInterfaceStyle = .dark
        case .light?: controller.overrideUserInterfaceStyle = .light
        case nil: controller.overrideUserInterfaceStyle = .unspecified
        }
    }
}

/// Mounts one `SongCommentsViewController` in SwiftUI.
struct SongCommentsController: UIViewControllerRepresentable {
    let track: Track
    var style: SongCommentsViewController.Style = .embedded
    /// Embedded lists load their first page when this first becomes true.
    var isActive = true
    var scheme: ColorScheme? = nil
    var onOpenReplies: ((CommentFloorTarget) -> Void)? = nil

    func makeUIViewController(context: Context) -> SongCommentsViewController {
        let controller = SongCommentsViewController(track: track, style: style)
        controller.isActive = isActive
        controller.onOpenReplies = onOpenReplies
        apply(scheme, to: controller)
        return controller
    }

    func updateUIViewController(_ controller: SongCommentsViewController, context: Context) {
        if controller.isActive != isActive { controller.isActive = isActive }
        controller.onOpenReplies = onOpenReplies
        apply(scheme, to: controller)
    }

    private func apply(_ scheme: ColorScheme?, to controller: UIViewController) {
        switch scheme {
        case .dark?: controller.overrideUserInterfaceStyle = .dark
        case .light?: controller.overrideUserInterfaceStyle = .light
        case nil: break
        }
    }
}
#endif
