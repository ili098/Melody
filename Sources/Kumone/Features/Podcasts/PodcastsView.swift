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
    private var edgeSwipe: UIPanGestureRecognizer?
    /// 这次边缘拖动是不是从最左侧开始的：是才允许接管，
    /// 否则列表的纵向滚动会被误判成返回。
    private var edgeSwipeArmed = false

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

        // SwiftUI 导航栏隐藏后系统不再提供边缘返回手势；这一页自己做一条。
        // 用普通 pan 而不是 UIScreenEdgePanGestureRecognizer：集合视图的
        // 纵向 pan 会先识别，屏幕边缘手势经常被它取消，左滑就退不出去。
        // 这里只接管「从最左侧开始、以横向为主」的拖动，并允许和列表
        // 滚动同时识别；推入播客详情后交给内层导航自己的左滑。
        let swipe = UIPanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
        swipe.delegate = self
        swipe.cancelsTouchesInView = false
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

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
              pan === edgeSwipe else { return true }
        guard navigation.viewControllers.count == 1 else {
            edgeSwipeArmed = false
            return false
        }
        let location = pan.location(in: view)
        let translation = pan.translation(in: view)
        guard location.x <= 36,
              translation.x > 0,
              abs(translation.x) >= abs(translation.y) else {
            edgeSwipeArmed = false
            return false
        }
        edgeSwipeArmed = true
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === edgeSwipe || otherGestureRecognizer === edgeSwipe
    }

    /// 跟着手指往右推整页，松手后超过阈值就交给 SwiftUI 弹出。
    @objc private func handleEdgePan(_ gesture: UIPanGestureRecognizer) {
        guard edgeSwipeArmed, navigation.viewControllers.count == 1 else { return }
        let translation = max(0, gesture.translation(in: view).x)
        switch gesture.state {
        case .changed:
            navigation.view.transform = CGAffineTransform(translationX: translation, y: 0)
        case .ended, .cancelled:
            let velocity = gesture.velocity(in: view).x
            let shouldClose = translation > 88 || (translation > 28 && velocity > 520)
            if shouldClose {
                navigation.view.transform = .identity
                edgeSwipeArmed = false
                onBack?()
            } else {
                UIView.animate(
                    withDuration: 0.26, delay: 0, usingSpringWithDamping: 0.9,
                    initialSpringVelocity: 0, options: [.curveEaseOut]
                ) {
                    self.navigation.view.transform = .identity
                }
            }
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
