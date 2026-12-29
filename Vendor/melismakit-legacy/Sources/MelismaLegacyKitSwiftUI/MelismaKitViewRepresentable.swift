import UIKit
import MelismaLegacyKit
import SwiftUI

/// The smallest SwiftUI bridge for the native lyric surface.
///
/// `LyricsView` remains the source of truth for rendering, playback time,
/// configuration, and callbacks. The host owns the view's lifetime and can
/// continue to call `load`, `install`, `synchronize`, and the interaction
/// methods directly. This wrapper only gives SwiftUI a place to mount the
/// AppKit or UIKit view; it does not mirror renderer state or add an
/// orchestration layer.
@MainActor
public struct MelismaKitViewRepresentable {
    public let view: LyricsView
    /// 每次 SwiftUI 刷新都会调用（宿主的词/TTML/当前歌任一变化都算）。
    /// 宿主把装载逻辑放这里：数据到达必然走到这条通道，不依赖任何
    /// 订阅链的时序。内部应自行判重，重复调用无副作用。
    public var onUpdate: ((LyricsView) -> Void)?

    public init(view: LyricsView, onUpdate: ((LyricsView) -> Void)? = nil) {
        self.view = view
        self.onUpdate = onUpdate
    }

    public init(_ view: LyricsView) {
        self.init(view: view)
    }
}

extension MelismaKitViewRepresentable: UIViewRepresentable {
    public typealias UIViewType = LyricsView

    public func makeUIView(context: Context) -> LyricsView {
        view
    }

    public func updateUIView(_ uiView: LyricsView, context: Context) {
        onUpdate?(uiView)
    }
}
