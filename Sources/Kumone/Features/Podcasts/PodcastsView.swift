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
            // 导航栏不铺自己的材质：页面全屏铺到状态栏下面，标题和返回
            // 按钮直接浮在内容上，顶部不会再出现一条浅色横带。
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationDestination(item: $route) { id in
                PodcastRadioScreen(radioID: id)
            }
    }
}

/// 一档播客（上游同款 `PodcastRadioViewController`），推入 SwiftUI 导航栈。
struct PodcastRadioScreen: View {
    let radioID: Int

    var body: some View {
        PodcastRadioPageRepresentable(radioID: radioID)
            // 和播客主页一样全屏：页面铺到状态栏 / 标签栏后面，
            // 上下不再露出底色横带。
            .ignoresSafeArea()
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            // 导航栏只留返回按钮：页内头部已经有封面和名字，导航栏再写一遍
            // 就是同一行标题重复出现两次。
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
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
        // 不要再追加顶部内边距：SwiftUI 的大标题栏已经把内容让开了，
        // 再叠一层就会在标题下面留出一大块空白。
        controller.loadViewIfNeeded()
        return controller
    }

    func updateUIViewController(_ controller: PodcastsViewController, context: Context) {
        controller.onOpenRadio = { onOpenRadio($0) }
    }
}

private struct PodcastRadioPageRepresentable: UIViewControllerRepresentable {
    let radioID: Int
    var seed: PodcastRadio?

    func makeUIViewController(context: Context) -> PodcastRadioViewController {
        let controller = PodcastRadioViewController(radioID: radioID, seed: seed)
        controller.loadViewIfNeeded()
        controller.view.backgroundColor = .systemBackground
        return controller
    }

    func updateUIViewController(_ controller: PodcastRadioViewController, context: Context) {}
}
#endif
