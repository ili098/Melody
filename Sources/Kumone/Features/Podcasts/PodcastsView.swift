#if os(iOS)
import SwiftUI

/// 播客：上游同款的原生播客页面（`PodcastsViewController`）。
///
/// 入口在「我的」的「已下载」下面，用系统导航 push。导航栏交给 SwiftUI，
/// 不再套一层 `UINavigationController`：那层自带的大标题栏会在页面顶部
/// 压出一条白色横带，还会把左滑返回一起吃掉。
struct PodcastsView: View {
    @State private var route: PodcastRoute?

    var body: some View {
        PodcastPagesRepresentable(onOpenRadio: { route = PodcastRoute(id: $0) })
            .navigationTitle("播客")
            .navigationBarTitleDisplayMode(.large)
            // 上游下滑后是毛玻璃。UIKit 集合视图不归 SwiftUI 的滚动观察管，
            // 导航栏永远停在透明档，这里直接上常驻毛玻璃。
            .toolbarBackground(.visible, for: .navigationBar)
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

    final class Coordinator {
        var onOpenRadio: (Int) -> Void

        init(onOpenRadio: @escaping (Int) -> Void) {
            self.onOpenRadio = onOpenRadio
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onOpenRadio: onOpenRadio) }

    func makeUIViewController(context: Context) -> PodcastsViewController {
        let controller = PodcastsViewController()
        controller.onLoginRequired = { [weak controller] in controller?.presentLoginSheet() }
        controller.onOpenRadio = { [weak coordinator = context.coordinator] in
            coordinator?.onOpenRadio($0)
        }
        return controller
    }

    func updateUIViewController(_ controller: PodcastsViewController, context: Context) {
        context.coordinator.onOpenRadio = onOpenRadio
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
