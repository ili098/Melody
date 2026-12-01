#if os(iOS)
import SwiftUI

// kumone 的 iOS 部署目标是 16.0，原项目用了几个 iOS 17 才有的 API，
// 这里统一降级，避免低版本编译失败。

extension Animation {
    static func amsSmooth(duration: Double = 0.3, extraBounce: Double = 0) -> Animation {
        if #available(iOS 17.0, macOS 14.0, *) {
            return .smooth(duration: duration, extraBounce: extraBounce)
        }
        return .easeInOut(duration: duration)
    }
}

extension View {
    @ViewBuilder
    func amsSymbolBounce(value: Bool) -> some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            symbolEffect(.bounce, value: value)
        } else {
            self
        }
    }

    @ViewBuilder
    func amsContentTransitionReplace() -> some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            contentTransition(.symbolEffect(.replace))
        } else {
            self
        }
    }
}
#endif
