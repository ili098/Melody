#if os(iOS)
import SwiftUI

/// 播客：上游同款的原生播客页面（`PodcastsViewController`），整页呈现。
///
/// 入口在「我的」的「已下载」下面；页面自带导航栏，右上角「完成」收起。
struct PodcastsView: View {
    @Environment(\.dismiss) private var dismiss
    /// 从「我的」navigation push 进来时为 true：不再叠一层系统导航栏。
    var pushed: Bool = false

    var body: some View {
        PodcastPagesRepresentable(onClose: { dismiss() }, pushed: pushed)
            .toolbar(pushed ? .hidden : .visible, for: .navigationBar)
    }
}

/// 一档播客（上游同款 `PodcastRadioViewController`），用于在 SwiftUI 的
/// 导航栈里 push（搜索结果的播客）。
struct PodcastDetailView: View {
    let radio: PodcastRadio

    var body: some View {
        PodcastRadioRepresentable(radio: radio)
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

// MARK: - UIKit hosting

private struct PodcastPagesRepresentable: UIViewControllerRepresentable {
    let onClose: () -> Void
    /// 从「我的」push 进来：用左上角返回，模态时才是右上角「完成」。
    var pushed: Bool = false

    final class Coordinator {
        var onClose: () -> Void

        init(onClose: @escaping () -> Void) {
            self.onClose = onClose
        }

        func close() {
            onClose()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onClose: onClose) }

    func makeUIViewController(context: Context) -> UINavigationController {
        let root = PodcastsViewController()
        root.onLoginRequired = { [weak root] in root?.presentLoginSheet() }
        if pushed {
            root.navigationItem.leftBarButtonItem = UIBarButtonItem(
                image: UIImage(systemName: "chevron.backward"),
                primaryAction: UIAction { [weak coordinator = context.coordinator] _ in coordinator?.close() })
        } else {
            root.navigationItem.rightBarButtonItem = UIBarButtonItem(
                systemItem: .done,
                primaryAction: UIAction { [weak coordinator = context.coordinator] _ in coordinator?.close() })
        }
        let navigation = UINavigationController(rootViewController: root)
        navigation.navigationBar.prefersLargeTitles = true
        // 不透明栏 + 页面底色：半透明栏压在封面图上时，状态栏下面会留出
        // 一条和页面不同色的白边。
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = .systemBackground
        appearance.titleTextAttributes = [.foregroundColor: UIColor.label]
        appearance.largeTitleTextAttributes = [.foregroundColor: UIColor.label]
        navigation.navigationBar.standardAppearance = appearance
        navigation.navigationBar.scrollEdgeAppearance = appearance
        navigation.navigationBar.compactAppearance = appearance
        return navigation
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        context.coordinator.onClose = onClose
    }
}

private struct PodcastRadioRepresentable: UIViewControllerRepresentable {
    let radio: PodcastRadio

    func makeUIViewController(context: Context) -> PodcastRadioViewController {
        PodcastRadioViewController(radioID: radio.id, seed: radio)
    }

    func updateUIViewController(_ controller: PodcastRadioViewController, context: Context) {}
}
#endif
