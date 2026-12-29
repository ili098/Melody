#if os(iOS)
import SwiftUI
import UIKit

/// 把 SF Symbol 渲染成缓存的 3x 模板位图（isSymbolImage == false），
/// 这样 iOS 26/27 的 UITabBar 不会自动把未选中的描边图标换成 .fill，
/// 同时保留系统 Liquid Glass 的着色和光学校准。
/// 尺寸与 cilicili 的 AppTabBarIconRenderer 一致：
///   有文字：27×24 画布，22pt semibold
///   无文字：31×28 画布，25pt semibold，垂直居中
@MainActor
enum TabBarIconRenderer {
    private struct CacheKey: Hashable {
        let tab: IOSTab
        let isSelected: Bool
        let showsLabel: Bool
    }
    private static var cache: [CacheKey: UIImage] = [:]
    static let canvasSize = CGSize(width: 27, height: 24)
    static let symbolPointSize: CGFloat = 22
    static let iconOnlyCanvasSize = CGSize(width: 31, height: 28)
    static let iconOnlySymbolPointSize: CGFloat = 25
    private static let symbolConfiguration = UIImage.SymbolConfiguration(
        pointSize: symbolPointSize, weight: .semibold, scale: .medium)
    private static let iconOnlySymbolConfiguration = UIImage.SymbolConfiguration(
        pointSize: iconOnlySymbolPointSize, weight: .semibold, scale: .medium)
    private static let bottomBaselineInset: CGFloat = 0.5

    static func image(for tab: IOSTab, isSelected: Bool, showsLabel: Bool = true) -> UIImage {
        let key = CacheKey(tab: tab, isSelected: isSelected, showsLabel: showsLabel)
        if let cached = cache[key] { return cached }
        let symbolName = isSelected ? tab.selectedIcon : tab.icon
        let rendered = renderTemplateSymbol(named: symbolName, centeredVertically: !showsLabel)
        cache[key] = rendered
        return rendered
    }

    static func renderTemplateSymbol(named symbolName: String, centeredVertically: Bool = false) -> UIImage {
        let config = centeredVertically ? iconOnlySymbolConfiguration : symbolConfiguration
        let targetCanvasSize = centeredVertically ? iconOnlyCanvasSize : canvasSize
        guard let source = UIImage(systemName: symbolName, withConfiguration: config) else {
            return UIImage()
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let tintedSource = source.withTintColor(.black, renderingMode: .alwaysOriginal)
        let rendered = UIGraphicsImageRenderer(size: targetCanvasSize, format: format).image { _ in
            let maxW = targetCanvasSize.width
            let maxH = centeredVertically ? targetCanvasSize.height : (targetCanvasSize.height - bottomBaselineInset)
            let scaleRatio = min(1, min(maxW / max(tintedSource.size.width, 1), maxH / max(tintedSource.size.height, 1)))
            let drawSize = CGSize(
                width: tintedSource.size.width * scaleRatio,
                height: tintedSource.size.height * scaleRatio)
            let rawOriginY = centeredVertically
                ? (targetCanvasSize.height - drawSize.height) * 0.5
                : (targetCanvasSize.height - bottomBaselineInset - drawSize.height)
            let origin = CGPoint(
                x: ((targetCanvasSize.width - drawSize.width) * 0.5 * format.scale).rounded() / format.scale,
                y: (rawOriginY * format.scale).rounded() / format.scale)
            tintedSource.draw(in: CGRect(origin: origin, size: drawSize))
        }
        return rendered.withRenderingMode(.alwaysTemplate)
    }
}

extension IOSTab {
    @MainActor
    func tabBarIconImage(isSelected: Bool, showsLabel: Bool = true) -> UIImage {
        TabBarIconRenderer.image(for: self, isSelected: isSelected, showsLabel: showsLabel)
    }
}
#endif
