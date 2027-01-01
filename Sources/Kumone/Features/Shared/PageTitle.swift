import SwiftUI

///
///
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
    func pageLargeTitle(_ title: LocalizedStringKey) -> some View {
        modifier(PageLargeTitle(title: Text(title)))
    }

    func pageLargeTitle(verbatim title: String) -> some View {
        modifier(PageLargeTitle(title: Text(verbatim: title)))
    }
}
