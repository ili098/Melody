import SwiftUI

#if os(iOS)
import MelismaControls

public struct IOSMainWindow: View {
    @StateObject private var player = PlayerService.shared
    @StateObject private var account = AccountStore.shared
    @StateObject private var settings = SettingsManager.shared
    @StateObject private var toasts = ToastCenter.shared
    @StateObject private var updater = IOSUpdater.shared
    @StateObject private var tabBar = TabBarSettings.shared
    @StateObject private var updateCenter = LxUpdateCenter.shared
    @StateObject private var artworkStore = NowPlayingArtworkStore()
    @Namespace private var nowPlayingTransition
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase

    /// The app's intended scheme, read on this ancestor so the search-active
    /// tab environment can't invert it (#31).
    private var resolvedColorScheme: ColorScheme {
        settings.appearance.colorScheme ?? systemColorScheme
    }

    @State private var selectedTab: IOSTab = .home

    /// Returning from the lock screen every few minutes must not rescan

    /// every download and playlist each time.

    @State private var lastForegroundRefresh: Date?
    @State private var showLogin = false
    @State private var showSettings = false
    @State private var homePath: [Destination] = []
    @State private var explorePath: [Destination] = []
    @State private var fmPath: [Destination] = []
    @State private var searchPath: [Destination] = []
    @State private var libraryPath: [Destination] = []
    @State private var iPadPath: [Destination] = []
    /// 播放页自己的导航路径：点歌手/专辑时在播放页内 push，退出播放页时才
    /// 清空。这样播放页看起来被新页面盖住（像关闭了），返回一步又回到
    /// 播放页，播放不中断。
    @State private var playerNavPath: [Destination] = []
    /// 同一帧内是否还接受新的 push。
    ///
    /// 横向滚动区里的 `NavigationLink(value:)` 偶发双触发：点一张专辑，
    /// 专辑和相邻的链接在同一个 runloop 里先后入栈，最上面盖出一张
    /// 重复的歌手页，左滑返回才看得到真正要去的专辑。这里对「纯追加
    /// 一页」做帧内合并——一帧里已经 push 过就丢弃后续的；后退（数量
    /// 减少）、整段替换（状态恢复、popToRoot）不经过这个闸门。
    @State private var acceptsNavigationPush = true
    /// 上一次真正落栈的时间。SwiftUI 会把同一个手势再派给旁边复用中的
    /// NavigationLink，第二次 push 有时晚到一两个 RunLoop 之后——只在
    /// 同一帧内去重挡不住，表现为「进了专辑又盖出一层歌手页」。
    @State private var lastNavigationPushAt = ContinuousClock.now - .seconds(10)

    public init() {}

    public var body: some View {
        UpstreamGate { gatedBody }
            .tint(Theme.accent)
            .preferredColorScheme(settings.appearance.colorScheme)
    }

    private var gatedBody: some View {
        presentationRoot
            .modifier(OfflinePlaybackAlert(player: player, onDownloads: { openDestination(.downloaded) }, enabled: !player.showNowPlaying))
            .modifier(MeteredDownloadAlert(enabled: !player.showNowPlaying))
            .environmentObject(player)
            .environmentObject(account)
            .environmentObject(settings)
            .environmentObject(toasts)
            .environmentObject(artworkStore)
            .tint(Theme.accent)
            .preferredColorScheme(settings.appearance.colorScheme)
            .environment(\.openLogin, { showLogin = true })
            .environment(\.presentSettingsSheet, { showSettings = true })
            .environment(\.openDestination, openDestination)
            .modifier(PlaybackLifecycle())
            // 启动自动检查发现的更新弹窗挂主窗口：任何界面都能看到
            .sheet(item: $updateCenter.pendingGlobal) { pending in
                LxUpdateSheet(pending: pending)
                    .presentationDetents([.medium, .large])
            }
            .task {
                // 启动音源自动检查：完全在后台进行（脚本引擎的自有队列 +
                // actor），不阻塞主线程与启动动画；开关在 LX 音源页。
                if settings.autoCheckLxUpdates {
                    Task.detached(priority: .utility) {
                        try? await Task.sleep(nanoseconds: 6_000_000_000)
                        let scripts = await MainActor.run {
                            LxScriptStore.shared.enabledScripts
                        }
                        for script in scripts {
                            guard !Task.isCancelled else { return }
                            await LxPlaybackService.shared.reloadAndWarmup(
                                scriptID: script.id, mode: .auto)
                        }
                    }
                }
                // 启动预热 LX 脚本。脚本初始化要连 token，冷启动三到八秒；
                // 等用户点播放再跑，表现就是「点了半天不出声」。放到首帧
                // 之后单独起一个任务，不拖慢主界面和下载恢复。
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.2))
                    await LxPlaybackService.shared.warmUp()
                }
                await DownloadManager.shared.start()
                await account.bootstrap()
                if settings.autoCheckUpdates, DistributionChannel.current.allowsSelfUpdate {
                    IOSUpdater.shared.check(interactive: false)
                }
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active else { return }
                if let last = lastForegroundRefresh, Date().timeIntervalSince(last) < 300 { return }
                lastForegroundRefresh = Date()
                Task {
                    await DownloadManager.shared.refreshLibrary()
                    if DownloadManager.shared.network.connected { await account.refreshLibrary() }
                }
            }
            .onChange(of: tabBar.hidden) { _ in
                guard tabBar.isHidden(selectedTab) else { return }
                withAnimation(AppAnimation.standard) {
                    selectedTab = tabBar.visibleTabs.first ?? .library
                }
            }
            .task(id: settings.showMainWindowAmbientBackground) {
                artworkStore.setArtworkNeeded(settings.showMainWindowAmbientBackground)
            }
            .sheet(isPresented: $updater.showSheet) {
                IOSUpdaterSheet()
            }
            // Presented here rather than from the Library tab or the iPad
            // sidebar: a sheet hosted inside the tab view is re-hosted when
            // the tabs update, which reset its navigation (#191 review).
            .sheet(isPresented: $showSettings) {
                // Outside the modifiers above, so hand the sheet the same
                // environment the rest of the app gets.
                SettingsSheet(
                    titleDisplayMode: UIDevice.current.userInterfaceIdiom == .pad ? .inline : .automatic
                )
                .environmentObject(player)
                .environmentObject(account)
                .environmentObject(settings)
                .environmentObject(toasts)
                .environmentObject(artworkStore)
                .tint(Theme.accent)
                .preferredColorScheme(settings.appearance.colorScheme)
                .environment(\.openLogin, { showLogin = true })
                .environment(\.openDestination, openDestination)
            }
            .sheet(isPresented: $showLogin) {
                LoginSheet()
                    .environmentObject(account)
                    .environmentObject(toasts)
            }
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if let toast = toasts.current {
                        ToastView(toast: toast)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if !player.hasCurrentTrack {
                        PlaybackHandoffBanner()
                    }
                }
                .padding(.top, 8)
            }
            .animation(.spring(duration: 0.3), value: toasts.current)
            .animation(.spring(duration: 0.35), value: player.hasCurrentTrack)
    }

    @ViewBuilder
    private var presentationRoot: some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            if #available(iOS 18.0, *) {
                zoomNowPlayingRoot
            } else {
                // iOS 16/17 used to slide the page up in place, inside a
                // ZStack over the tabs. On iOS 17 that transition could stop
                // part way, leaving the page stuck short of the top (#213), so
                // these systems use the system cover too. Without the zoom
                // there is no system swipe to close it, so the page keeps its
                // own pull-down; what it uncovers is the cover's backdrop.
                systemNowPlayingRoot(usesSystemInteractiveDismissal: false)
            }
        } else {
            systemNowPlayingRoot(usesSystemInteractiveDismissal: true)
        }
    }

    private func systemNowPlayingRoot(usesSystemInteractiveDismissal: Bool) -> some View {
        appContent
            .fullScreenCover(isPresented: $player.showNowPlaying) {
                systemNowPlayingPresentation(
                    usesSystemInteractiveDismissal: usesSystemInteractiveDismissal
                )
            }
    }

    @available(iOS 18.0, *)
    private var zoomNowPlayingRoot: some View {
        appContent
            .fullScreenCover(isPresented: $player.showNowPlaying) {
                systemNowPlayingPresentation(usesSystemInteractiveDismissal: true)
                    .navigationTransition(
                        .zoom(
                            sourceID: NowPlayingTransitionID.surface,
                            in: nowPlayingTransition
                        )
                    )
            }
    }

    @ViewBuilder
    private func systemNowPlayingPresentation(usesSystemInteractiveDismissal: Bool) -> some View {
        // A clear cover background sends iOS 17 into an endless layout pass
        // over the page: the cover never comes up and the app freezes at
        // full CPU (#213, reproduced on the iOS 17.5 simulator). Earlier
        // systems keep the cover's own background.
        if #available(iOS 18.0, *) {
            nowPlayingPresentation(usesSystemInteractiveDismissal: usesSystemInteractiveDismissal)
                .presentationBackground(.clear)
        } else {
            nowPlayingPresentation(usesSystemInteractiveDismissal: usesSystemInteractiveDismissal)
        }
    }

    @ViewBuilder
    private var appContent: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            MainWindow(path: $iPadPath)
        } else {
            tabInterface
                .overlay {
                    if settings.showMainWindowAmbientBackground {
                        MainWindowAmbientBackground(
                            colors: artworkStore.colors,
                            intensity: settings.mainWindowAmbientBackgroundIntensity
                        )
                        .ignoresSafeArea()
                    }
                }
        }
    }

    private func nowPlayingPresentation(usesSystemInteractiveDismissal: Bool) -> some View {
        // The cover animates its own way out; a SwiftUI animation would only
        // be layered on top of it.
        IOSNowPlayingPresentation(
            isPresented: $player.showNowPlaying,
            mode: settings.nowPlayingMode,
            usesSystemInteractiveDismissal: usesSystemInteractiveDismissal,
            showsDragIndicator: playerNavPath.isEmpty,
            dismissAnimation: nil
        ) {
            NavigationStack(path: pushGated($playerNavPath)) {
                NowPlayingView(onOpenDestination: openDestinationInPlayer)
                    .environmentObject(player)
                    .environmentObject(account)
                    .environmentObject(settings)
                    // 栈内页面（歌手/专辑）里再点别的跳转，也要留在播放页
                    // 的导航里，不能把播放页关掉跳去主窗口。
                    .environment(\.openDestination, openDestinationInPlayer)
                    .appDestinations()
            }
            // 播放页真正关闭时清空内部导航，下次打开是干净的。
            .onDisappear { playerNavPath.removeAll() }
        }
        .modifier(NowPlayingLoginPresenter())
        // A fullScreenCover sits above the root toast overlay, so re-host the
        // same ToastCenter on the page (#182).
        .overlay(alignment: .top) {
            if let toast = toasts.current {
                ToastView(toast: toast)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: toasts.current)
        .environmentObject(toasts)
    }

    @ViewBuilder
    private var tabInterface: some View {
        if #available(iOS 26.0, *) {
            // iOS 26 原生液态玻璃底栏。搜索用 `.search` 角色，和上游一致：
            // 它固定在右端，下滑收起时左边当前页 + 右边搜索两个圆钮。
            iOS26TabInterface
        } else {
            customTabInterface
        }
    }

    /// Attach the bottom mini-player accessory only when something is playing.
    /// Leaving the modifier on with empty content still renders an empty,
    /// translucent accessory platter above the tab bar when idle (#35), so we
    /// apply it conditionally.
    @available(iOS 26.0, *)
    private var iOS26TabInterface: some View {
        iOS26TabView
            // 保留 iOS 26 的「下滑收起」：收起后就是用户要的
            // 左边头像、右边搜索两个圆钮 + 中间迷你播放器。
            .tabBarMinimizeBehavior(.onScrollDown)
            // 底部边缘渐变模糊（开关在 设置 → 底部栏）
            .modifier(BottomScrollEdgeBlurModifier(tabBar: tabBar, isPageEnabled: true))
            // Apply the accessory through a ViewModifier so the TabView keeps a
            // single identity across the hasCurrentTrack toggle. An if/else here
            // churns the TabView identity, which detaches the accessory's
            // matchedTransitionSource and makes the now-playing zoom anchor at
            // the screen centre (#57); not applying it when idle keeps the empty
            // accessory platter gone (#35).
            .modifier(MiniPlayerAccessoryModifier(
                isActive: player.hasCurrentTrack,
                transitionNamespace: nowPlayingTransition,
                colorScheme: resolvedColorScheme
            ))
    }

    @available(iOS 26.0, *)
    private var iOS26TabView: some View {
        TabView(selection: $selectedTab) {
            if !tabBar.isHidden(.home) {
                Tab(value: IOSTab.home) {
                    tabStack(.home) { HomeView() }
                } label: {
                    tabBarLabel(.home)
                }
            }

            if !tabBar.isHidden(.explore) {
                Tab(value: IOSTab.explore) {
                    tabStack(.explore) { ExploreView() }
                } label: {
                    tabBarLabel(.explore)
                }
            }

            if !tabBar.isHidden(.fm) {
                Tab(value: IOSTab.fm) {
                    tabStack(.fm) { FMView() }
                } label: {
                    tabBarLabel(.fm)
                }
            }

            if !tabBar.isHidden(.library) {
                Tab(value: IOSTab.library) {
                    tabStack(.library) { IOSLibraryView(showLogin: $showLogin) }
                } label: {
                    tabBarLabel(.library)
                }
            }

            if !tabBar.isHidden(.search) {
                Tab(value: IOSTab.search, role: .search) {
                    tabStack(.search) { SearchView(query: "") }
                } label: {
                    tabBarLabel(.search)
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .defaultAdaptableTabBarPlacement(.automatic)
    }

    /// 底部栏 Tab 标签：开关开启时显示「图标 + 文字」，关闭时只显示图标。
    /// 无文字时图标用 25pt semibold（有文字时系统默认约 22pt），和 cilicili 的无文字图标一样大。
    @ViewBuilder
    private func tabBarLabel(_ tab: IOSTab) -> some View {
        if tabBar.showsTabBarLabels {
            Label {
                Text(tab.title)
            } icon: {
                Image(systemName: tab.icon)
            }
        } else {
            Image(systemName: tab.icon)
                .font(.system(size: 25, weight: .semibold))
                .accessibilityLabel(tab.title)
        }
    }

    private var customTabInterface: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                page(.home) { tabStack(.home) { HomeView() } }
                page(.explore) { tabStack(.explore) { ExploreView() } }
                page(.fm) { tabStack(.fm) { FMView() } }
                page(.search) { tabStack(.search) { SearchView(query: "") } }
                page(.library) { tabStack(.library) { IOSLibraryView(showLogin: $showLogin) } }
            }

            VStack(spacing: 8) {
                if player.hasCurrentTrack {
                    IOSMiniPlayerBar(presentation: .legacyOverlay)
                        .nowPlayingTransitionSource(in: nowPlayingTransition)
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                GlassTabBar(items: Self.tabItems.filter { !tabBar.isHidden($0.tab) },
                            selection: $selectedTab) { tab in
                    popToRoot(tab)
                }
            }
            .padding(.bottom, 6)
        }
        .animation(AppAnimation.standard, value: player.hasCurrentTrack)
    }

    private func popToRoot(_ tab: IOSTab) {
        switch tab {
        case .home: homePath = []
        case .explore: explorePath = []
        case .fm: fmPath = []
        case .search: searchPath = []
        case .library: libraryPath = []
        }
    }

    private func openDestination(_ destination: Destination) {
        player.showNowPlaying = false
        if UIDevice.current.userInterfaceIdiom == .pad {
            iPadPath.appendIfNotCurrent(destination)
            return
        }

        let path = pushGatedBinding(for: selectedTab)
        var destinations = path.wrappedValue
        destinations.appendIfNotCurrent(destination)
        path.wrappedValue = destinations
    }

    /// 播放页内部导航：不退出播放页，直接在它自己的 NavigationStack 里 push。
    /// 返回时回到播放页，而不是主窗口列表。
    private func openDestinationInPlayer(_ destination: Destination) {
        playerNavPath.appendIfNotCurrent(destination)
    }

    @ViewBuilder
    private func tabStack<Content: View>(
        _ tab: IOSTab,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        NavigationStack(path: pushGatedBinding(for: tab)) {
            content().appDestinations()
        }
        .publishesWindowHorizontalInsets()
        .modifier(BottomScrollEdgeBlurModifier(tabBar: tabBar, isPageEnabled: true))
    }

    @ViewBuilder
    private func page<Content: View>(
        _ tab: IOSTab,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        content()
            .opacity(selectedTab == tab ? 1 : 0)
            .allowsHitTesting(selectedTab == tab)
            .zIndex(selectedTab == tab ? 1 : 0)
    }

    private func pushGatedBinding(for tab: IOSTab) -> Binding<[Destination]> {
        pushGated(rawBinding(for: tab))
    }

    private func rawBinding(for tab: IOSTab) -> Binding<[Destination]> {
        switch tab {
        case .home: return $homePath
        case .explore: return $explorePath
        case .fm: return $fmPath
        case .search: return $searchPath
        case .library: return $libraryPath
        }
    }

    /// 纯追加一页时做帧内合并；其余写法（pop、整段恢复）原样放行。
    private func pushGated(_ base: Binding<[Destination]>) -> Binding<[Destination]> {
        Binding(
            get: { base.wrappedValue },
            set: { newValue in
                let old = base.wrappedValue
                let isSingleAppend = newValue.count == old.count + 1
                    && newValue.prefix(old.count).elementsEqual(old)
                if isSingleAppend {
                    guard acceptsNavigationPush else { return }
                    // 一次跳转后的 0.6 秒内不再接受新的追加：页面切换动画
                    // 本来就要 0.35 秒左右，真人不可能在这段时间里点开
                    // 下一页，晚到的追加只可能是同一个手势的幽灵回放。
                    guard ContinuousClock.now - lastNavigationPushAt > .milliseconds(600)
                    else { return }
                    acceptsNavigationPush = false
                    lastNavigationPushAt = .now
                    DispatchQueue.main.async { self.acceptsNavigationPush = true }
                }
                base.wrappedValue = newValue
            }
        )
    }
}

enum IOSTab: String, Hashable, CaseIterable {
    case home, explore, fm, search, library
}

extension IOSMainWindow {
    static let tabItems: [GlassTabBar.Item] = [
        .init(tab: .home, title: "推荐", icon: "house"),
        .init(tab: .explore, title: "精选", icon: "square.grid.2x2"),
        .init(tab: .fm, title: "漫游", icon: "dot.radiowaves.left.and.right"),
        .init(tab: .search, title: "搜索", icon: "magnifyingglass"),
        .init(tab: .library, title: "我的", icon: "person.crop.circle"),
    ]
}

private enum NowPlayingTransitionID {
    static let surface = "now-playing-surface"
}

/// Login requested from the player must be presented by the player itself:
/// the main window is already presenting its full-screen cover on iOS 18+.
/// Keeping this state here also makes cancellation return to the same player.
private struct NowPlayingLoginPresenter: ViewModifier {
    @EnvironmentObject private var account: AccountStore
    @State private var showLogin = false

    func body(content: Content) -> some View {
        content
            .environment(\.openLogin, { showLogin = true })
            .sheet(isPresented: $showLogin) {
                LoginSheet()
                    .environmentObject(account)
            }
    }
}

// MARK: - Mini player bar for iOS

@available(iOS 26.0, *)
private struct MiniPlayerAccessoryModifier: ViewModifier {
    let isActive: Bool
    let transitionNamespace: Namespace.ID
    let colorScheme: ColorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            // iOS 26.1+：modifier 常驻，用 isEnabled 控制显隐，避免拆装
            // modifier 导致的底栏重排与转场锚点丢失。
            content.tabViewBottomAccessory(isEnabled: isActive) {
                IOSMiniPlayerAccessory(transitionNamespace: transitionNamespace)
                    // Pin the scheme so the search-active tab environment
                    // doesn't flip the bar's text to white (#31).
                    .environment(\.colorScheme, colorScheme)
            }
        } else if isActive {
            content.tabViewBottomAccessory {
                IOSMiniPlayerAccessory(transitionNamespace: transitionNamespace)
                    // Pin the scheme so the search-active tab environment
                    // doesn't flip the bar's text to white (#31).
                    .environment(\.colorScheme, colorScheme)
            }
        } else {
            content
        }
    }
}

@available(iOS 26.0, *)
private struct IOSMiniPlayerAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @State private var lastKnownPlacementIsInline: Bool?
    let transitionNamespace: Namespace.ID

    var body: some View {
        IOSMiniPlayerBar(presentation: presentation)
            // Match the complete system accessory, never only its artwork.
            .nowPlayingTransitionSource(in: transitionNamespace)
            .onChange(of: placementIsInline, initial: true) { _, isInline in
                if let isInline { lastKnownPlacementIsInline = isInline }
            }
    }

    private var placementIsInline: Bool? {
        placement.map { $0 == .inline }
    }

    private var presentation: IOSMiniPlayerBar.Presentation {
        NowPlayingPresentationMetrics.shouldUseInlineMiniPlayerLayout(
            placementIsInline: placementIsInline,
            lastKnownPlacementIsInline: lastKnownPlacementIsInline
        ) ? .inlineAccessory : .bottomAccessory
    }
}

private extension View {
    @ViewBuilder
    func nowPlayingTransitionSource(in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            matchedTransitionSource(
                id: NowPlayingTransitionID.surface,
                in: namespace
            )
        } else {
            // Pre-18 slides the full-screen cover up; there is no zoom to
            // pair with.
            self
        }
    }
}

/// Renders mini-player content inside either a system-owned tab accessory or
/// the material-backed compatibility overlay used before iOS 26.
///
/// Do not add a background for `bottomAccessory` or `inlineAccessory`: the
/// tab view owns their Liquid Glass surface and adding another material creates
/// a visibly nested card.
struct IOSMiniPlayerBar: View {
    enum Presentation {
        case bottomAccessory
        case inlineAccessory
        case legacyOverlay

        var isInline: Bool { self == .inlineAccessory }
        var drawsBackground: Bool { self == .legacyOverlay }
    }

    @EnvironmentObject private var player: PlayerService
    let presentation: Presentation

    var body: some View {
        playerBarSurface
            .simultaneousGesture(expandGesture)
    }

    @ViewBuilder
    private var playerBarSurface: some View {
        if presentation.drawsBackground {
            content
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        } else {
            content
        }
    }

    private var content: some View {
        Group {
            if presentation.isInline {
                inlineContent
            } else {
                expandedContent
            }
        }
    }

    /// 正常（未收起）的迷你播放器：保持原来的三键弹簧控件和字号。
    private var expandedContent: some View {
        HStack(spacing: 4) {
            Button(action: showNowPlaying) {
                trackSummary
            }
            .buttonStyle(.plain)
            .accessibilityLabel(nowPlayingAccessibilityLabel)
            .accessibilityHint("打开正在播放")
            .accessibilityIdentifier("mini-player-now-playing")

            // 上游 1.0 的物理弹簧控件：按压回弹、播放/暂停形变、
            // 上一首/下一首三箭头接力全部在 Core Animation 渲染服务器
            // 执行。热区 44pt、图标大小和旧版一致（播放 15、切歌 14）。
            TransportControls(
                isPlaying: player.isPlaying,
                canSkipPrevious: !player.isFMMode,
                configuration: transportConfiguration,
                onPrevious: { player.previous() },
                onPlayPause: { player.togglePlayPause() },
                onNext: { player.next() }
            )
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
    }

    /// 下滑收起（inline）的迷你播放器：只留封面 + 歌名 + 播放键，控件 36pt。
    private var inlineContent: some View {
        HStack(spacing: 8) {
            Button(action: showNowPlaying) {
                trackSummary
            }
            .buttonStyle(.plain)
            .accessibilityLabel(nowPlayingAccessibilityLabel)
            .accessibilityHint("打开正在播放")
            .accessibilityIdentifier("mini-player-now-playing")

            playPauseButton
        }
        // 收起态封面比展开态稍向右一点（leading 14 / trailing 8）。
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity)
    }

    /// 收起态也复用同一份 MelismaControls 播放/暂停弹簧控件（和未收起时一致）。
    private var playPauseButton: some View {
        PlayPauseButton(
            isPlaying: player.isPlaying,
            configuration: transportConfiguration
        ) {
            player.togglePlayPause()
        }
    }

    /// 未收起和收起态共用的控件配置（热区 44pt、播放 15、切歌 34）。
    private var transportConfiguration: ControlConfiguration {
        ControlConfiguration(
            metrics: ControlMetrics(
                hitSize: 44,
                playSymbolSize: 15,
                // 同样按 1/3 箭头比例换算：34 的舞台约 11pt 高，
                // 比播放/暂停略小，和旧版 14pt 的切歌图标接近。
                skipSymbolSize: 34,
                spacing: 0
            ),
            style: ControlStyle(
                tintColor: .primary,
                hapticFeedback: .none
            ),
            accessibilityLabels: ControlAccessibilityLabels(
                play: "播放",
                pause: "暂停",
                previous: "上一首",
                next: "下一首"
            )
        )
    }

    private var trackSummary: some View {
        // 收起态只有歌名一行，垂直居中对齐封面；展开态保持顶部对齐（歌名 + 歌手两行）。
        HStack(alignment: presentation.isInline ? .center : .top, spacing: 8) {
            CachedAsyncImage(url: player.currentTrack?.album.picUrl?.resizedImageURL(128))
                .frame(width: artworkSize, height: artworkSize)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 1)

            VStack(alignment: .leading, spacing: metadataSpacing) {
                titleLabel

                if !presentation.isInline {
                    Text(player.currentTrack?.artistNames ?? "")
                        .font(artistFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: presentation.isInline ? .leading : .topLeading)
        }
        .contentShape(Rectangle())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 收起后字号不缩小；标题超过 15 个字时只把尾部渐隐掉，
    /// 而不是先把整行字压小。
    private var titleLabel: some View {
        let name = player.currentTrack?.name ?? ""
        return Text(name)
            .font(titleFont)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .mask {
                if presentation.isInline, name.count > 15 {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.68),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                } else {
                    Rectangle().fill(.black)
                }
            }
    }

    private var artworkSize: CGFloat {
        presentation.isInline ? 30 : 32
    }

    private var titleFont: Font {
        .system(size: 13, weight: .semibold)
    }

    private var artistFont: Font {
        .system(size: 10)
    }

    private var metadataSpacing: CGFloat {
        presentation.isInline ? 2 : 3
    }

    private var nowPlayingAccessibilityLabel: String {
        let title = player.currentTrack?.name ?? String(localized: "正在播放")
        guard let artist = player.currentTrack?.artistNames, !artist.isEmpty else {
            return title
        }
        return "\(title)，\(artist)"
    }

    private var expandGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onEnded { value in
                guard NowPlayingPresentationMetrics.shouldExpandFromMiniPlayer(
                    translation: value.translation.height,
                    predictedTranslation: value.predictedEndTranslation.height
                ) else { return }
                showNowPlaying()
            }
    }

    private func showNowPlaying() {
        player.showNowPlaying = true
    }
}

// MARK: - iOS Library View

struct IOSLibraryView: View {
    @Binding var showLogin: Bool
    @EnvironmentObject private var account: AccountStore
    @Environment(\.presentSettingsSheet) private var presentSettingsSheet
    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""

    var body: some View {
        List {
            // Profile / Login header
            Section {
                SyncedLoginButtons()
                if let profile = account.profile {
                    HStack(spacing: 14) {
                        CachedAsyncImage(url: profile.avatarUrl?.resizedImageURL(128))
                            .frame(width: 52, height: 52)
                            .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(profile.nickname)
                                    .font(.headline)
                                if profile.vipType > 0 {
                                    VIPBadge()
                                }
                            }
                            if let sig = profile.signature, !sig.isEmpty {
                                Text(sig)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    Button {
                        showLogin = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.badge.plus")
                                .font(.system(size: 32))
                                .foregroundStyle(Theme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("登录账号")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("同步我喜欢的音乐、歌单与每日推荐")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }

            Section {
                NavigationLink(value: Destination.downloaded) {
                    Label("已下载", systemImage: "arrow.down.circle.fill")
                }
                NavigationLink(value: Destination.podcasts) {
                    Label("播客", systemImage: "mic.fill")
                }
            }

            if account.hasAuthCookie {
                Section("我的音乐") {
                    if let liked = account.likedSongsPlaylist {
                        NavigationLink(value: Destination.playlist(liked.id)) {
                            Label("我喜欢的音乐", systemImage: "heart.fill")
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    NavigationLink(value: Destination.daily) {
                        Label("每日推荐", systemImage: "calendar")
                    }
                    NavigationLink(value: Destination.recents) {
                        Label("最近播放", systemImage: "clock.fill")
                    }
                    NavigationLink(value: Destination.collections) {
                        Label("我的收藏", systemImage: "star.fill")
                    }
                    NavigationLink(value: Destination.cloud) {
                        Label("音乐云盘", systemImage: "icloud.fill")
                    }
                }

                if !account.createdPlaylists.isEmpty {
                    Section {
                        ForEach(account.createdPlaylists) { playlist in
                            NavigationLink(value: Destination.playlist(playlist.id)) {
                                HStack(spacing: 10) {
                                    CachedAsyncImage(url: playlist.coverURL?.resizedImageURL(80), animated: false)
                                        .frame(width: 32, height: 32)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(playlist.name)
                                            .font(.system(size: 14))
                                            .lineLimit(1)
                                        Text("\(playlist.trackCount) 首")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("创建的歌单")
                            Spacer()
                            Button {
                                showNewPlaylist = true
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                        }
                    }
                }

                if !account.subscribedPlaylists.isEmpty {
                    Section("收藏的歌单") {
                        ForEach(account.subscribedPlaylists) { playlist in
                            NavigationLink(value: Destination.playlist(playlist.id)) {
                                HStack(spacing: 10) {
                                    CachedAsyncImage(url: playlist.coverURL?.resizedImageURL(80), animated: false)
                                        .frame(width: 32, height: 32)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(playlist.name)
                                            .font(.system(size: 14))
                                            .lineLimit(1)
                                        Text("\(playlist.trackCount) 首")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Section {
                PlayerClearanceSpacer()
                    .listRowBackground(Color.clear)
            }
        }
        .pageLargeTitle("我的")
        // 让顶部账号区与「推荐」页的每日推荐卡片同高，整体内容上移一点。
        .contentMargins(.top, Theme.Layout.pageTopPadding + 8, for: .scrollContent)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    presentSettingsSheet()
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("设置")
            }
        }
        .alert("新建歌单", isPresented: $showNewPlaylist) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("创建") {
                let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
                newPlaylistName = ""
                guard !name.isEmpty else { return }
                Task {
                    do {
                        try await MusicAPI.createPlaylist(name: name, isPrivate: false)
                        await account.refreshLibrary()
                        ToastCenter.shared.show(String(localized: "歌单已创建"))
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            }
            Button("取消", role: .cancel) { newPlaylistName = "" }
        }
    }
}
#endif


// MARK: - 底部边缘渐变模糊

/// 对应 cilicili 的 BottomScrollEdgeBlurPolicy / NativeBottomScrollEdgeBlurModifier：
/// 开关打开时用系统 `.soft` 样式的底部滚动边缘效果，关闭时隐藏底部边缘效果。
/// 仅在 iOS 26+ 有意义，更早的系统直接原样返回。
private struct BottomScrollEdgeBlurModifier: ViewModifier {
    @ObservedObject var tabBar: TabBarSettings
    let isPageEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            let usesSoft = tabBar.bottomEdgeBlurEnabled && isPageEnabled
            content
                .scrollEdgeEffectStyle(usesSoft ? .soft : nil, for: .bottom)
                .scrollEdgeEffectHidden(isPageEnabled && !tabBar.bottomEdgeBlurEnabled, for: .bottom)
        } else {
            content
        }
    }
}
