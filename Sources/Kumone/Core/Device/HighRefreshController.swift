#if os(iOS)
import QuartzCore
import SwiftUI

/// "强制 120Hz" switch. Off follows the system; on keeps a display link that
/// requests the maximum frame rate while the app is in the foreground.
@MainActor
final class HighRefreshController: ObservableObject {
    static let shared = HighRefreshController()

    private var link: CADisplayLink?

    private init() {}

    func apply(enabled: Bool) {
        link?.invalidate()
        link = nil
        guard enabled else { return }
        let proxy = DisplayLinkProxy()
        let newLink = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick))
        newLink.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        newLink.add(to: .main, forMode: .common)
        link = newLink
    }
}

private final class DisplayLinkProxy: NSObject {
    @objc func tick() {}
}
#endif
