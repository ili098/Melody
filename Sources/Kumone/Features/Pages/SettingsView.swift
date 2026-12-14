import SwiftUI
#if os(macOS)
import Combine
#endif

#if os(iOS)
/// The iOS Settings sheet: its navigation stack, title and 完成 button around
/// `SettingsView`. Present it from the app's root (`presentSettingsSheet`).
///
/// Presented from inside the Library tab, the sheet was re-hosted whenever
/// the tab view updated, so changing a setting from a pushed page (picking a
/// sound effect, say) reset the stack and popped the page back to the root.
/// It also keeps the stack apart from `SettingsView`, which re-renders on
/// every settings change.
struct SettingsSheet: View {
    var titleDisplayMode: NavigationBarItem.TitleDisplayMode = .automatic
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openDestination) private var openDestination
    @State private var path: [SettingsView.SettingsPage] = []

    @ObservedObject private var toasts = ToastCenter.shared

    var body: some View {
        NavigationStack(path: $path) {
            SettingsView()
                .navigationTitle("设置")
                .navigationBarTitleDisplayMode(titleDisplayMode)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
                .overlay(alignment: .top) {
                    if let toast = toasts.current {
                        ToastView(toast: toast)
                            .padding(.top, 8)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.spring(duration: 0.3), value: toasts.current)
                .navigationDestination(for: SettingsView.SettingsPage.self) { page in
                    switch page {
                    case .storage:
                        StorageSpaceView {
                            dismiss()
                            openDestination(.downloaded)
                        }
                    case .soundEffects:
                        SoundEffectsPage()
                    case .tabBar:
                        TabBarSettingsView()
                    case .lxSources:
                        LxSourcesView()
                    case .lyricsAppearance:
                        LyricsAppearanceView()
                    case .lyricMatching:
                        LyricMatchingSettingsView()
                    }
                }
        }
    }
}
#endif

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openDestination) private var openDestination
    #if os(iOS)
    @ObservedObject private var tabBar = TabBarSettings.shared
    #endif
    #if os(macOS)
    @AppStorage(SettingsManager.Keys.menuBarPlayer) private var showMenuBarPlayer = false
    @State private var navigationPath: [SettingsPage] = []
    #endif

    fileprivate enum SettingsPage: Hashable {
        case storage
        case lxSources
        case lyricsAppearance
        case lyricMatching
        #if os(iOS)
        case soundEffects
        case tabBar
        #endif
        #if os(macOS)
        case shortcuts
        #endif
    }

    var body: some View {
        #if os(macOS)
        NavigationStack(path: $navigationPath) { settingsForm }
            .toolbar {
                if !navigationPath.isEmpty {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            _ = navigationPath.popLast()
                        } label: {
                            Label("返回", systemImage: "chevron.backward")
                        }
                        .labelStyle(.iconOnly)
                    }
                }
            }
            .background(SettingsWindowToolbar(onClose: { navigationPath.removeAll() }))
            .frame(width: 520, height: 620)
            .overlay(alignment: .top) { SettingsToastOverlay() }
        #else
        // Navigation lives in `SettingsSheet`, which observes no settings.
        settingsForm
        #endif
    }

    private var settingsForm: some View {
        Form {
            Section("播放") {
                Picker("音质", selection: $settings.audioQuality) {
                    ForEach(AudioQuality.allCases) { quality in
                        Text(quality.displayName).tag(quality)
                    }
                }
                Picker("下载音质", selection: $settings.downloadQuality) {
                    Text("跟随播放音质").tag(AudioQuality?.none)
                    ForEach(AudioQuality.allCases) { quality in
                        Text(quality.displayName).tag(Optional(quality))
                    }
                }
                NavigationLink(value: SettingsPage.lxSources) {
                    HStack {
                        Text("LX 音源")
                        Spacer()
                        Text(LxScriptStore.shared.enabledScripts.count == 0
                             ? "未导入"
                             : "\(LxScriptStore.shared.enabledScripts.count) 个已启用")
                            .foregroundStyle(.secondary)
                    }
                }
                #if os(iOS)
                Toggle("预加载下一首", isOn: $settings.preloadsNextTrack)
                Toggle("播放缓存", isOn: $settings.enableAudioCache)
                Toggle("启动时自动播放", isOn: $settings.autoPlayOnLaunch)
                Toggle("歌词渲染诊断", isOn: $settings.showsLyricsRenderDiagnostics)
                NavigationLink(value: SettingsPage.soundEffects) {
                    HStack {
                        Text("音效")
                        Spacer()
                        Text(settings.soundEffectPreset.displayName)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityValue(settings.soundEffectPreset.displayName)
                .accessibilityIdentifier("settingsSoundEffectsButton")
                #endif
            }
            #if os(macOS)

            AutoMixSettingsSection()
            #endif
            #if os(iOS)
            Section("AutoMix") {
                Toggle("智能混音", isOn: $settings.automixEnabled)
                Text("让歌曲丝滑衔接，让听感更流畅")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if settings.automixEnabled {
                    Toggle("自动过渡", isOn: $settings.automixTransitionsEnabled)
                    Toggle("响度均衡", isOn: $settings.loudnessCompensationEnabled)
                    Toggle("总是混音", isOn: $settings.autoMixAlways)
                    if settings.autoMixAlways {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("混音提前")
                            Spacer()
                            Text(settings.autoMixLeadSeconds <= 0
                                 ? "自动"
                                 : "\(Int(settings.autoMixLeadSeconds.rounded())) 秒")
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: $settings.autoMixLeadSeconds,
                            in: 0...20,
                            step: 1)
                        Text("0 为跟随歌曲分析自动决定；大于 0 时固定提前这么多秒开始交叉淡入。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    }
                }
            }
            #endif


            Section("外观") {
                Toggle("动态封面", isOn: $settings.animatedArtwork)
                #if os(iOS)
                Picker("播放器背景", selection: $settings.playerBackgroundStyle) {
                    ForEach(PlayerBackgroundStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                if settings.playerBackgroundStyle == .flowingLight {
                    Toggle("重拍暗角", isOn: $settings.showBeatVignette)
                    Text("跟着重拍给流动光影加一层暗角脉冲，默认关闭。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                #endif
                Picker("主题", selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                #if os(macOS)
                // macOS only renders two now-playing layouts — 黑胶 and the
                // regular page; the iOS 沉浸/简洁 options all fall back to the
                // regular page here, so offering four was misleading (#105).
                // Map any non-vinyl value onto 经典模式 so a stored default (e.g.
                // 沉浸模式) still shows a valid selection.
                Picker("播放页模式", selection: Binding(
                    get: { settings.nowPlayingMode == .vinyl ? .vinyl : .classic },
                    set: { settings.nowPlayingMode = $0 }
                )) {
                    Text(NowPlayingMode.vinyl.displayName).tag(NowPlayingMode.vinyl)
                    Text(NowPlayingMode.classic.displayName).tag(NowPlayingMode.classic)
                }
                #else
                // iPhone 只保留两种真正不同的播放页：黑胶（封面为主）与
                // 沉浸（歌词/大封面）。经典和简洁跟黑胶共用大部分版面，
                // 四个选项只会让人反复试。
                Picker("播放页模式", selection: Binding(
                    get: { settings.nowPlayingMode == .vinyl ? .vinyl : .immersive },
                    set: { settings.nowPlayingMode = $0 }
                )) {
                    Text(NowPlayingMode.vinyl.displayName).tag(NowPlayingMode.vinyl)
                    Text(NowPlayingMode.immersive.displayName).tag(NowPlayingMode.immersive)
                }
                if settings.nowPlayingMode == .immersive {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("大封面位置")
                            Spacer(minLength: 0)
                            Text(Self.artworkOffsetLabel(settings.immersiveArtworkOffset))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(
                            value: $settings.immersiveArtworkOffset,
                            in: SettingsManager.immersiveArtworkOffsetRange
                        )
                        Text("只影响沉浸播放页的大封面，负值上移、正值下移")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("歌词位置")
                            Spacer(minLength: 0)
                            Text(Self.artworkOffsetLabel(settings.portraitLyricsOffset))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(
                            value: $settings.portraitLyricsOffset,
                            in: SettingsManager.portraitLyricsOffsetRange
                        )
                        Text("竖屏歌词页整体上下微调；控制栏收起后按同一位置排版，不会再跳一下")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("底部按钮位置")
                            Spacer(minLength: 0)
                            Text(Self.controlsOffsetLabel(settings.immersiveControlsOffset))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(
                            value: $settings.immersiveControlsOffset,
                            in: SettingsManager.immersiveControlsOffsetRange
                        )
                        Text("调整最下面那排功能按钮（歌词、隔空播放、音效、评论、队列）的上下位置，进度条和播放键不动")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Picker("横屏播放页样式", selection: $settings.landscapeNowPlayingStyle) {
                    ForEach(LandscapeNowPlayingStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                Text("iPhone 横放或 iPad 打开播放页时使用；竖屏仍按上面的「播放页模式」")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #endif
                Toggle("点击封面打开专辑", isOn: $settings.openAlbumOnArtworkClick)
                Toggle("显示 VIP 标识", isOn: $settings.showsVipBadge)
                Toggle("显示歌词翻译", isOn: $settings.showLyricsTranslation)
                Toggle("逐字歌词（卡拉OK）", isOn: $settings.verbatimLyrics)
                Text("只对平台提供逐字时间轴的歌曲生效；普通 LRC 歌词整行高亮，不按字数摊时间。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("日文歌词读音", selection: $settings.lyricsAnnotation) {
                    ForEach(LyricsAnnotation.allCases) { annotation in
                        Text(annotation.displayName).tag(annotation)
                    }
                }
                Text("罗马音在歌词上方另起一行，汉字读音把假名标在汉字正上方；缺少官方罗马音时自动生成读音")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("主界面环境色", isOn: $settings.showMainWindowAmbientBackground)
                if settings.showMainWindowAmbientBackground {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("背景色强度")
                            Spacer()
                            Text("\(Int(settings.mainWindowAmbientBackgroundIntensity * 100))%")
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: $settings.mainWindowAmbientBackgroundIntensity,
                            in: SettingsManager.mainWindowAmbientBackgroundIntensityRange,
                            step: 0.1
                        )
                        HStack {
                            Text("50%")
                            Spacer()
                            Text("150%")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                #if os(macOS)
                Toggle("桌面歌词", isOn: $settings.showDesktopLyrics)
                if settings.showDesktopLyrics {
                    Toggle("桌面歌词水平居中", isOn: $settings.desktopLyricsCentered)
                }
                Text("在屏幕上悬浮显示当前歌词，可拖动调整位置")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #endif
                #if os(iOS)
                NavigationLink(value: SettingsPage.tabBar) {
                    HStack {
                        Text("底部栏")
                        Spacer()
                        Text("\(tabBar.visibleTabs.count) / \(IOSTab.allCases.count) 个显示")
                            .foregroundStyle(.secondary)
                    }
                }
                #endif
                NavigationLink(value: SettingsPage.lyricsAppearance) {
                    HStack {
                        Text("歌词页调整")
                        Spacer()
                        Text("\(Int(settings.lyricsFontSize)) pt · 左 \(Int(settings.duetLeftInset)) / 右 \(Int(settings.duetRightInset))")
                            .foregroundStyle(.secondary)
                    }
                }
                NavigationLink(value: SettingsPage.lyricMatching) {
                    HStack {
                        Text("歌词匹配")
                        Spacer()
                        Text(settings.smartLyricMatching ? "智能匹配" : "仅网易云")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("存储") {
                NavigationLink(value: SettingsPage.storage) {
                    Label("存储空间", systemImage: "internaldrive")
                }
            }

            #if os(macOS)
            Section("通用") {
                Toggle("在菜单栏显示", isOn: $showMenuBarPlayer)
                NavigationLink(value: SettingsPage.shortcuts) {
                    Label("快捷键", systemImage: "keyboard")
                }
            }
            #endif

            SyncSettingsSection()

            Section("账号") {
                if let profile = account.profile {
                    LabeledContent("当前账号", value: profile.nickname)
                    Button("退出登录", role: .destructive) {
                        Task {
                            do { try await AccountStore.shared.logout() }
                            catch { ToastCenter.shared.show(error.localizedDescription) }
                        }
                    }
                } else {
                    Text("未登录")
                        .foregroundStyle(.secondary)
                }
            }

            if showsUpdateControls {
                Section("更新") {
                    Toggle("启动时自动检查更新", isOn: $settings.autoCheckUpdates)
                    Text("关闭后启动不再自动弹出更新提示，仍可手动检查更新")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    #if os(iOS)
                    if DistributionChannel.current == .sideload {
                        Button {
                            IOSUpdater.shared.check(interactive: true)
                        } label: {
                            Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                        }
                        Text("装有 TrollStore（巨魔）可在应用内一键自动安装；否则可下载 IPA 用侧载工具重装（登录状态与设置保留）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    #endif
                }
            }

            Section {
                VStack(spacing: 2) {
                    Text("Kumone")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(appVersionAndBuild)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
                .padding(.bottom, 32)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(appVersionAccessibilityLabel)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .navigationDestination(for: SettingsPage.self) { page in
            Group {
                switch page {
                case .storage:
                    StorageSpaceView {
                        openDestination(.downloaded)
                    }
                case .shortcuts:
                    ShortcutSettingsView()
                case .lxSources:
                    LxSourcesView()
                case .lyricsAppearance:
                    LyricsAppearanceView()
                case .lyricMatching:
                    LyricMatchingSettingsView()
                }
            }
            .navigationBarBackButtonHidden()
            .toolbar(removing: .title)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    switch page {
                    case .storage: Text("存储空间").font(.headline)
                    case .shortcuts: Text("快捷键").font(.headline)
                    case .lxSources: Text("LX 音源").font(.headline)
                    case .lyricsAppearance: Text("歌词页调整").font(.headline)
                    case .lyricMatching: Text("歌词匹配").font(.headline)
                    }
                }
            }
        }
        #endif
    }

    /// Sparkle on macOS; on iOS only sideload builds carry an updater.
    private var showsUpdateControls: Bool {
        #if os(iOS)
        return DistributionChannel.current.allowsSelfUpdate
        #else
        return true
        #endif
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private var appBuild: String? {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    }

    /// "0.1.0 (2)": version, then build in brackets, both read from the bundle.
    private var appVersionAndBuild: String {
        guard let build = appBuild, !build.isEmpty else { return appVersion }
        return "\(appVersion) (\(build))"
    }

    private var appVersionAccessibilityLabel: String {
        if let build = appBuild, !build.isEmpty {
            return "Kumone, version \(appVersion), build \(build)"
        }
        return "Kumone, version \(appVersion)"
    }

    private static func artworkOffsetLabel(_ value: Double) -> String {
        if abs(value) < 1 { return "居中" }
        return value < 0 ? "上移 \(Int(-value.rounded()))" : "下移 \(Int(value.rounded()))"
    }

    private static func controlsOffsetLabel(_ value: Double) -> String {
        let delta = value - SettingsManager.immersiveControlsDefaultOffset
        if abs(delta) < 1 { return "默认" }
        return delta < 0 ? "上移 \(Int(-delta.rounded()))" : "下移 \(Int(delta.rounded()))"
    }

}

#if os(macOS)
private struct SettingsToastOverlay: View {
    @ObservedObject private var toasts = ToastCenter.shared

    var body: some View {
        Group {
            if let toast = toasts.current {
                ToastView(toast: toast)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, 12)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(.spring(duration: 0.3), value: toasts.current)
        .allowsHitTesting(false)
    }
}

/// Keep navigation and the title in the native, compact titlebar toolbar.
/// Settings scenes retain their view state when closed, so reset the path here.
struct SettingsWindowToolbar: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> ToolbarHost {
        let view = ToolbarHost()
        view.onClose = onClose
        return view
    }

    func updateNSView(_ nsView: ToolbarHost, context: Context) {
        nsView.onClose = onClose
        nsView.updateToolbar()
    }

    final class ToolbarHost: NSView {
        var onClose: () -> Void = {}
        private var closeObserver: AnyCancellable?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            closeObserver = window.map { window in
                NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
                    .sink { [weak self] _ in self?.onClose() }
            }
            updateToolbar()
        }

        func updateToolbar() {
            guard let window, window.toolbarStyle != .unifiedCompact else { return }
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window, window.toolbarStyle != .unifiedCompact else { return }
                window.toolbarStyle = .unifiedCompact
            }
        }
    }
}
#endif
