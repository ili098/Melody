import SwiftUI

/// 页面大标题。
///
/// iOS 26 起系统提供「标题与工具栏按钮同排」的大标题模式
/// （`toolbarTitleDisplayMode(.inlineLarge)`）：标题比传统大标题更靠上，
/// 右侧还能直接放按钮（例如「我的」页的设置），向上滚动时随导航栏一起
/// 收起，不需要自绘。老系统回退标准大标题，滚动收起的行为一致。
///
/// 这几个页面 macOS 也在用，桌面端保持原来的 `navigationTitle` 不变。
struct PageLargeTitle: ViewModifier {
    let title: Text

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            content
                .navigationTitle(title)
                .toolbarTitleDisplayMode(.inlineLarge)
        } else {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.large)
        }
        #else
        content.navigationTitle(title)
        #endif
    }
}

extension View {
    /// 系统大标题（本地化文案）。
    func pageLargeTitle(_ title: LocalizedStringKey) -> some View {
        modifier(PageLargeTitle(title: Text(title)))
    }

    /// 系统大标题（运行时拼接的文案，例如「搜索：关键词」）。
    func pageLargeTitle(verbatim title: String) -> some View {
        modifier(PageLargeTitle(title: Text(verbatim: title)))
    }
}
