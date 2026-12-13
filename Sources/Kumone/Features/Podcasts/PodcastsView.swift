#if os(iOS)
import SwiftUI

/// 播客：上游同款的原生播客页面（`PodcastsViewController`）。
///
/// 入口在「我的」的「已下载」下面，用系统导航 push。导航栏交给 SwiftUI，
/// 不再套一层 `UINavigationController`：那层自带的大标题栏会在页面顶部
/// 压出一条白色横带，还会把左滑返回一起吃掉。
struct PodcastsView: View {
    @State private var route: PodcastRoute?
    @State private var scrolled = false

    var body: some View {
        PodcastPagesRepresentable(
            onOpenRadio: { route = PodcastRoute(id: $0) },
            onScroll: { offset in
                let past = offset > 8
                if past != scrolled { scrolled = past }
            }
        )
        .navigationTitle("播客")
        .navigationBarTitleDisplayMode(.large)
        // 和系统/上游一致：停在顶部时导航栏透明，内容滚上去才浮出毛玻璃。
        // UIKit 集合视图不归 SwiftUI 的滚动观察管，这里自己盯 contentOffset。
        .toolbarBackground(scrolled ? .visible : .hidden, for: .navigationBar)
        .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        .navigationDestination(item: $route) { route in
            PodcastRadioScreen(radioID: route.id)
        }
    }
}

/// 一档播客（上游同款 `PodcastRadioViewController`），推入 SwiftUI 导航栈。
struct PodcastRadioScreen: View {
    let radioID: Int
    @State private var title = String(localized: "播客")

    var body: some View {
        PodcastRadioPageRepresentable(radioID: radioID, onTitleChange: { title = $0 })
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
    }
}

/// 搜索等列表里的播客（带完整的 `PodcastRadio`，可以先显示名字）。
struct PodcastDetailView: View {
    let radio: PodcastRadio

    var body: some View {
        PodcastRadioPageRepresentable(radioID: radio.id, seed: radio)
            .navigationTitle(radio.name)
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

private struct PodcastRoute: Identifiable, Hashable {
    let id: Int
}

// MARK: - UIKit hosting

private struct PodcastPagesRepresentable: UIViewControllerRepresentable {
    let onOpenRadio: (Int) -> Void
    var onScroll: ((CGFloat) -> Void)?

    final class Coordinator {
        var onOpenRadio: (Int) -> Void
        var onScroll: ((CGFloat) -> Void)?
        private var observation: NSKeyValueObservation?

        init(onOpenRadio: @escaping (Int) -> Void) {
            self.onOpenRadio = onOpenRadio
        }

        /// 上游页面是纯 UIKit 集合视图，SwiftUI 的导航栏看不到它的滚动。
        /// 这里直接 KVO 它的 contentOffset，用来驱动导航栏的毛玻璃。
        func observeScroll(in view: UIView) {
            guard observation == nil else { return }
            guard let scrollView = Self.firstScrollView(in: view) else { return }
            observation = scrollView.observe(\.contentOffset, options: [.initial, .new]) { [weak self] scroll, _ in
                let offset = scroll.contentOffset.y + scroll.adjustedContentInset.top
                DispatchQueue.main.async { self?.onScroll?(offset) }
            }
        }

        private static func firstScrollView(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView { return scroll }
            for subview in view.subviews {
                if let found = firstScrollView(in: subview) { return found }
            }
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onOpenRadio: onOpenRadio) }

    func makeUIViewController(context: Context) -> PodcastsViewController {
        let controller = PodcastsViewController()
        controller.onLoginRequired = { [weak controller] in controller?.presentLoginSheet() }
        controller.onOpenRadio = { [weak coordinator = context.coordinator] in
            coordinator?.onOpenRadio($0)
        }
        // 页面本身是浅色分组背景；不显式铺底时，SwiftUI 容器会在
        // 集合视图没铺满的地方露出一条系统白边。
        controller.view.backgroundColor = .systemGroupedBackground
        controller.loadViewIfNeeded()
        DispatchQueue.main.async { [weak coordinator = context.coordinator, weak controller] in
            guard let controller else { return }
            coordinator?.observeScroll(in: controller.view)
        }
        return controller
    }

    func updateUIViewController(_ controller: PodcastsViewController, context: Context) {
        context.coordinator.onOpenRadio = onOpenRadio
        context.coordinator.onScroll = onScroll
        controller.onOpenRadio = { [weak coordinator = context.coordinator] in
            coordinator?.onOpenRadio($0)
        }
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
        return controller
    }

    func updateUIViewController(_ controller: PodcastRadioViewController, context: Context) {
        context.coordinator.onTitleChange = onTitleChange
    }
}
#endif
