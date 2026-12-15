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
    /// 弹窗的强制外观。沉浸播放页本身固定深色，评论弹窗必须跟着深色，
    /// 否则 iOS 26 展开到 large detent 时会露出系统浅色底（整片白）。
    var scheme: ColorScheme? = nil

    /// 「查看 N 条回复」：楼层不复用 UIKit 的 pageSheet，而是回到这里
    /// 用和评论区完全相同的弹窗壳（同样的 detent、把手、滚动行为、玻璃底
    /// 和配色）再开一层，两处观感一致。
    @State private var floorTarget: CommentFloorTarget?

    var body: some View {
        SongCommentsController(track: track, style: .sheet, scheme: scheme) { target in
            floorTarget = target
        }
        .ignoresSafeArea(edges: .bottom)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // 只有把手能把弹窗拉到 large。默认的 `.automatic` 会把列表里
        // 的上滑当成「把弹窗拉大」的手势，表现就是随便滑一下评论就
        // 顶到全屏——这里必须显式改成 `.scrolls`：拖动只滚列表，
        // 不再改变 detent。
        .presentationContentInteraction(.scrolls)
        .preferredColorScheme(scheme)
        .accessibilityIdentifier("songCommentsSheet")
        .sheet(item: $floorTarget) { target in
            SongCommentFloorView(track: track, target: target, scheme: scheme)
        }
    }
}

/// 楼层：和评论区共用同一个弹窗外壳，只是内容换成「原评论 + 全部回复」。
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
    /// `nil` 表示跟随系统 / 外层环境。
    var scheme: ColorScheme? = nil
    /// 评论区把「查看回复」交给外层 SwiftUI 时用。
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

    /// 只在外层明确给了外观时才覆盖 UIKit 这一层。`.embedded` 自己在
    /// viewDidLoad 里固定深色，外层没给值时保持不动，免得被冲成浅色。
    private func apply(_ scheme: ColorScheme?, to controller: UIViewController) {
        switch scheme {
        case .dark?: controller.overrideUserInterfaceStyle = .dark
        case .light?: controller.overrideUserInterfaceStyle = .light
        case nil: break
        }
    }
}
#endif
