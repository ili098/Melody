import SwiftUI

#if os(iOS)
/// The iPhone now-playing lyrics with the song's comments one page to their
/// right: swipe left for the comments, right for the lyrics again. Songs
/// without a public thread (cloud uploads), or with the swipe turned off in
/// settings (#225), show the lyrics alone.
struct NowPlayingLyricsPager<Lyrics: View>: View {
    private enum Page: Hashable {
        case lyrics, comments
    }

    /// Whether the lyrics are on screen. Hiding them returns to the lyrics
    /// page, so they open on the lyrics next time.
    let isShown: Bool
    /// The layout's horizontal margin. Pages slide edge to edge across it
    /// and keep it inside.
    let horizontalInset: CGFloat
    private let lyrics: Lyrics

    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var settings: SettingsManager
    @State private var page = Page.lyrics

    init(isShown: Bool, horizontalInset: CGFloat, @ViewBuilder lyrics: () -> Lyrics) {
        self.isShown = isShown
        self.horizontalInset = horizontalInset
        self.lyrics = lyrics()
    }

    var body: some View {
        // 分页结构必须稳定。以前 `if 有评论` 会在「有评论 / 没评论」的歌之间
        // 把整棵 TabView 换掉，歌词页跟着被销毁重建：旧面板留在内存里继续跑
        // （诊断里同时出现 11 个 surface），新面板却挂在一个还没显示的分页
        // 容器下（祖先 alpha=0）——渲染器判定自己不可见，从那一刻起不再出帧，
        // 表现为「整首没有歌词，也滑不动」。现在只有评论页是条件插入的，
        // 歌词页永远在同一个位置、同一个身份。
        if settings.swipeToComments {
            TabView(selection: $page) {
                lyrics
                    .padding(.horizontal, horizontalInset)
                    .tag(Page.lyrics)
                // 评论页永远占一个位置，哪怕这首歌没有公开评论：子视图
                // 数量固定，歌词页的身份才不会随「这首歌有没有评论」变化
                // 被销毁重建。页数 1↔2 变一次，UIKit 分页容器就会把歌词
                // 单元格藏起来（诊断里的 `hidden by UIKitPagingCell`），
                // 表现就是整首没有歌词、也滑不动。
                Group {
                    if let track = player.currentTrack,
                       SongCommentsMenuButton.isAvailable(for: track) {
                        // The shared iOS comments controller: 推荐 / 最热 / 最新,
                        // paging, floors and the share card all live in it.
                        SongCommentsController(track: track, style: .embedded,
                                               isActive: isShown && page == .comments)
                            .id(track.id)
                    } else {
                        Color.clear
                    }
                }
                .padding(.horizontal, max(horizontalInset - 16, 0))
                .tag(Page.comments)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .padding(.horizontal, -horizontalInset)
            .overlay(alignment: .bottom) {
                if !settings.hidesLyricsPageIndicator, hasComments {
                    pageIndicator
                }
            }
            .onChange(of: isShown) { shown in
                guard !shown, page != .lyrics else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { page = .lyrics }
            }
            .onChange(of: hasComments) { available in
                // 切到一首没有评论的歌：评论页没有内容，选中页要跟回来。
                guard !available, page != .lyrics else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { page = .lyrics }
            }
            .onChange(of: player.currentTrack?.id) { _ in
                // 换歌回到歌词页：评论属于上一首，停在评论页只会是一片
                // 空白，用户还以为这歌没歌词。
                guard page != .lyrics else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { page = .lyrics }
            }
        } else {
            lyrics
        }
    }

    private var hasComments: Bool {
        guard let track = player.currentTrack else { return false }
        return SongCommentsMenuButton.isAvailable(for: track)
    }

    private var pageIndicator: some View {
        HStack(spacing: 6) {
            ForEach([Page.lyrics, .comments], id: \.self) { item in
                Capsule()
                    .fill(.white.opacity(item == page ? 0.8 : 0.28))
                    .frame(width: item == page ? 14 : 5, height: 5)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: page)
        .padding(.bottom, 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
