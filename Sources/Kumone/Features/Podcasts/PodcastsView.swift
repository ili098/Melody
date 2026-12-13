#if os(iOS)
import SwiftUI
import UIKit

/// 「我的 → 已下载」下面的播客页。
///
/// 页面本体还是上游的 `PodcastsViewController`（`UICollectionViewCompositionalLayout`
/// + diffable data source），但导航交给 SwiftUI：和「我喜欢的音乐」一样，
/// 用系统的返回按钮与左滑返回，不再自己搭一条导航控制器。
struct PodcastsView: View {
    @State private var route: Int?

    var body: some View {
        PodcastPagesRepresentable { route = $0 }
            // 全屏：页面铺到状态栏、Home 指示条、标签栏后面，系统栏直接
            // 压在内容上，上下不再露出底色横带。
            .ignoresSafeArea()
            // 导航栏 / 标签栏后面也铺同一块底色。
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("播客")
            .navigationBarTitleDisplayMode(.large)
            // 上游下滑后是毛玻璃。UIKit 集合视图不归 SwiftUI 的滚动观察管，
            // 这里直接常驻毛玻璃，和系统大标题栏的观感一致。
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .navigationDestination(item: $route) { id in
                PodcastRadioScreen(radioID: id)
            }
    }
}

/// 一档播客（上游同款 `PodcastRadioViewController`），推入 SwiftUI 导航栈。
struct PodcastRadioScreen: View {
    let radioID: Int
    @State private var title = String(localized: "播客")

    var body: some View {
        PodcastRadioPageRepresentable(radioID: radioID, onTitleChange: { title = $0 })
            // 和播客主页一样全屏：页面铺到状态栏 / 标签栏后面，
            // 上下不再露出底色横带。
            .ignoresSafeArea()
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// 搜索等列表里的播客（带完整的 `PodcastRadio`，可以先显示名字）。
struct PodcastDetailView: View {
    let radio: PodcastRadio
    @State private var title = String(localized: "播客")

    var body: some View {
        PodcastRadioPageRepresentable(
            radioID: radio.id, seed: radio,
            onTitleChange: { title = $0 })
            .ignoresSafeArea()
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// 搜索等列表里的一张播客封面卡。
struct PodcastCard: View {
    let radio: PodcastRadio

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CachedAsyncImage(url: radio.picUrl?.resizedImageURL(384))
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text(radio.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var subtitle: String {
        if let text = radio.recommendText, !text.isEmpty { return text }
        if let host = radio.dj?.nickname, !host.isEmpty { return host }
        return String(localized: "\(radio.programCount) 期")
    }
}

// MARK: - UIKit hosting

/// 播客主页：直接挂上游页面，导航栏由 SwiftUI 负责（系统返回按钮 + 左滑）。
private struct PodcastPagesRepresentable: UIViewControllerRepresentable {
    let onOpenRadio: (Int) -> Void

    func makeUIViewController(context: Context) -> PodcastsViewController {
        let controller = PodcastsViewController()
        controller.onLoginRequired = { [weak controller] in
            controller?.presentLoginSheet()
        }
        controller.onOpenRadio = { onOpenRadio($0) }
        controller.view.backgroundColor = .systemGroupedBackground
        // 全屏后系统栏是叠在内容上的：给滚动内容让出大标题栏与标签栏
        // 的高度，滚动时内容仍然从毛玻璃下面穿过去。
        controller.loadViewIfNeeded()
        controller.additionalSafeAreaInsets = UIEdgeInsets(
            top: 96, left: 0, bottom: 88, right: 0)
        return controller
    }

    func updateUIViewController(_ controller: PodcastsViewController, context: Context) {
        controller.onOpenRadio = { onOpenRadio($0) }
    }
}

private struct PodcastRadioPageRepresentable: UIViewControllerRepresentable {
    let radioID: Int
    var seed: PodcastRadio?
    var onTitleChange: ((String) -> Void)?

    final class Coordinator {
        var onTitleChange: ((String) -> Void)?

        init(onTitleChange: ((String) -> Void)?) {
            self.onTitleChange = onTitleChange
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTitleChange: onTitleChange) }

    func makeUIViewController(context: Context) -> PodcastRadioViewController {
        let controller = PodcastRadioViewController(radioID: radioID, seed: seed)
        controller.onTitleChange = { [weak coordinator = context.coordinator] in
            coordinator?.onTitleChange?($0)
        }
        // 全屏后系统栏叠在内容上：给滚动的头部/节目列表让出内联导航栏
        // 与标签栏的高度。
        controller.loadViewIfNeeded()
        controller.view.backgroundColor = .systemBackground
        controller.additionalSafeAreaInsets = UIEdgeInsets(
            top: 60, left: 0, bottom: 88, right: 0)
        return controller
    }

    func updateUIViewController(_ controller: PodcastRadioViewController, context: Context) {
        context.coordinator.onTitleChange = onTitleChange
    }
}
#endif
