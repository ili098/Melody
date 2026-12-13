#if os(iOS)
import SwiftUI
import UIKit

/// 「我的 → 已下载」下面的播客页。
///
/// 整页就是上游的 `PodcastsViewController`（`UICollectionViewCompositionalLayout`
/// + diffable data source 的原生页面），外面套一个属于这一页自己的
/// `UINavigationController`：大标题、下滑毛玻璃、左滑返回都交给系统，
/// 和上游 App 里的层级完全一致。SwiftUI 这边的导航栏在这页隐藏，
/// 避免两条栏叠在一起顶出一条白边。
struct PodcastsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PodcastsHostRepresentable(onBack: { dismiss() })
            // 整页铺满屏幕：状态栏、Home 指示条、底部标签栏后面都由
            // 内嵌导航控制器自己的安全区处理。不 ignore 的话，SwiftUI
            // 会在这些区域露出自己的底色，看起来就是上下两条白边。
            .ignoresSafeArea()
            .toolbar(.hidden, for: .navigationBar)
    }
}

/// 一档播客（上游同款 `PodcastRadioViewController`），推入 SwiftUI 导航栈。
/// 搜索结果等从外面打开时走这里。
struct PodcastRadioScreen: View {
    let radioID: Int
    @State private var title = String(localized: "播客")

    var body: some View {
        PodcastRadioPageRepresentable(radioID: radioID, onTitleChange: { title = $0 })
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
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

// MARK: - UIKit hosting

/// 播客主页的宿主：内嵌一条导航控制器，页面本身、推入的播客详情、
/// 大标题与模糊导航栏全部是上游原生的那一套。
private struct PodcastsHostRepresentable: UIViewControllerRepresentable {
    let onBack: () -> Void

    func makeUIViewController(context: Context) -> PodcastsHostController {
        let controller = PodcastsHostController()
        controller.onBack = onBack
        return controller
    }

    func updateUIViewController(_ controller: PodcastsHostController, context: Context) {
        controller.onBack = onBack
    }
}

private final class PodcastsHostController: UIViewController,
                                          UINavigationControllerDelegate,
                                          UIGestureRecognizerDelegate {
    var onBack: (() -> Void)?

    private let navigation = UINavigationController()
    private let root = PodcastsViewController()
    private var edgeSwipe: UIScreenEdgePanGestureRecognizer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigation.navigationBar.prefersLargeTitles = true
        navigation.delegate = self
        navigation.viewControllers = [root]

        addChild(navigation)
        navigation.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(navigation.view)
        NSLayoutConstraint.activate([
            navigation.view.topAnchor.constraint(equalTo: view.topAnchor),
            navigation.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            navigation.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            navigation.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        navigation.didMove(toParent: self)

        root.onLoginRequired = { [weak root] in root?.presentLoginSheet() }
        // SwiftUI 的导航栏在这页是隐藏的，返回按钮由这条系统导航栏提供。
        root.navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "chevron.backward"),
            style: .plain,
            target: self,
            action: #selector(goBack)
        )

        // SwiftUI 导航栏隐藏后系统不再提供边缘返回手势；这一页自己做一条，
        // 只在根页生效，推入播客详情后让内层导航自己的左滑接管。
        let swipe = UIScreenEdgePanGestureRecognizer(
            target: self, action: #selector(handleEdgePan(_:)))
        swipe.edges = .left
        swipe.delegate = self
        view.addGestureRecognizer(swipe)
        edgeSwipe = swipe
    }

    func navigationController(_ navigationController: UINavigationController,
                              didShow viewController: UIViewController, animated: Bool) {
        edgeSwipe?.isEnabled = navigationController.viewControllers.count == 1
    }

    @objc private func goBack() {
        onBack?()
    }

    @objc private func handleEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard navigation.viewControllers.count == 1 else { return }
        let translation = gesture.translation(in: view).x
        switch gesture.state {
        case .ended:
            if translation > 72 { onBack?() }
        default:
            break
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
