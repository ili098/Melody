import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import MelismaBackground
import MelismaControls
#endif

/// Immersive full-window now-playing page: artwork-tinted gradient backdrop,
/// large artwork on the left, big synced lyrics on the right.
struct NowPlayingView: View {
    let onOpenDestination: (Destination) -> Void

    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var lyricsCursor = PlayerService.shared.lyricsCursor
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var settings: SettingsManager
    #if os(macOS)
    @EnvironmentObject private var artworkStore: NowPlayingArtworkStore
    #endif
    #if os(iOS)
    @Environment(\.dismissNowPlayingAction) private var dismissNowPlayingAction
    @Environment(\.dismissNowPlayingDragAction) private var dismissNowPlayingDragAction
    #endif

    #if os(iOS)
    @State private var loadedArtwork = CachedImageState()
    @State private var loadedArtworkColors: ArtworkColors = .fallback
    #endif
    @State private var activeIndex: Int?
    @State private var isUserScrolling = false
    @State private var showLyricsOnMobile = false
    @State private var showQueueOnMobile = false
    /// 播放页这一次打开是否已经做过「进入即大封面」的复位。
    ///
    /// 不能只用 onAppear：播放页里点歌手/专辑会 push 新页面，返回时
    /// onAppear 会再触发一次，把用户刚切到的歌词页又打回大封面。
    @State private var preparedEntryState = false
    /// Lyrics or comments in the regular page's right column (macOS, iPad).
    @State private var regularColumnPage = RegularColumnPage.lyrics
    #if os(iOS)
    @State private var showSoundEffects = false
    /// 控制栏位置调节面板。面板浮在页面上方，拖动滑块时能直接看到
    /// 底部控制栏跟着上下走。
    @State private var showsControlsTuner = false
    /// 沉浸竖屏歌词页：控制栏 5 秒无操作自动收起，点歌词/上滑唤出。
    @State private var showsImmersiveControls = true
    @State private var immersiveActivity = 0
    /// 控制栏浮层的实际高度：歌词底部渐隐区按它计算，收起后底部
    /// 点击唤醒区也按它铺满。
    @State private var immersiveChromeHeight: CGFloat = 0
    /// 控制栏自动收起后，底部浮出的「轻点显示控制栏」提示。
    @State private var showsChromeWakeHint = false
    /// 提示文字的呼吸动画相位。
    @State private var chromeWakeHintBreathing = false
    /// 提示的 3 秒计时代号：再次收起/唤出时作废旧计时。
    @State private var chromeWakeHintGeneration = 0
    /// 底部功能键里的评论入口。
    @State private var showsImmersiveComments = false
    /// 上次控制栏交互的时间：拖动的高频 onChanged 只触发节流重排
    @State private var lastControlInteraction = Date.distantPast
    /// 上滑累计，避免一指轻微抖动就收起。
    @State private var lyricsScrollUpAccum: CGFloat = 0
    /// Held here rather than by the controls so the panel can sit above the
    /// whole page, with a catcher that closes it on a tap anywhere else.
    @State private var showsVolumeControl = false
    /// 沉浸页大封面左右拖动时的水平位移，松手回弹。
    @State private var artworkSwipeOffset: CGFloat = 0
    /// 流体 Stage 路径下歌词区域的全局矩形（占位视图上报，传给 stage 的 lyricsFrame）。
    @State private var fluidLyricsFrame: CGRect? = nil
    /// 流体 Stage 路径下歌词区域底部实际让开的控制栏高度（pt）。
    /// 控制栏可见时让歌词在进度条上方淡出；拖动歌词期间冻结，松手后再同步。
    @State private var fluidLyricsAppliedInset: CGFloat = 0
    /// 用户正在拖动歌词（Stage 路径）：拖动中改 lyricsFrame 高度会打断滚动。
    @State private var fluidLyricsDragging = false
    #endif

    var body: some View {
        GeometryReader { geo in
            let isCompact = geo.size.width < 720
            ZStack {
                backdrop(isCompact: isCompact)

                if isCompact {
                    compactLayout(size: geo.size)
                } else {
                    #if os(iOS)
                    switch settings.landscapeNowPlayingStyle {
                    case .classic:
                        regularLayout(size: geo.size)
                    case .immersive:
                        landscapeImmersiveLayout(size: geo.size)
                    }
                    #else
                    regularLayout(size: geo.size)
                    #endif
                }
            }
            // Pin to the screen width so an intrinsically-wide child can never
            // stretch the ZStack and push the corner overlays off-screen.
            .frame(width: geo.size.width)
            #if os(iOS)
            // 不透明黑底：播放页做交互式返回、或者流体背景的 Metal
            // 图层在转场里被提前移除时，plusLighter 的歌词不能直接
            // 叠到后面的发现页上——那会让歌词颜色在滑动过程中变一次、
            // 回来又变一次。黑底保证转场全程歌词的混色对象不变。
            .background(Color.black)
            #endif
            #if os(iOS)
            .overlayPreferenceValue(CompactVolumeButtonAnchorKey.self) { anchor in
                volumeLayer(buttonAnchor: anchor)
            }
            #endif
            #if os(macOS)
            .overlay(alignment: .topTrailing) {
                // Toward the top-trailing corner, level with the window
                // buttons (#128): a 36pt bubble whose center matches the 14pt
                // traffic lights (y 19…33 inside the 52pt titlebar). Clear of
                // the leading corner, where the sidebar toggle sits on the
                // page below.
                collapseButton(diameter: 36, glyphSize: 14)
                    .padding(.top, 8)
                    .padding(.trailing, 24)
            }
            #else
            .overlay(alignment: .topLeading) {
                if showsClassicChrome(isCompact: isCompact) {
                    collapseButton(diameter: 36, glyphSize: 14)
                        .padding(.top, 20)
                        .padding(.leading, 20)
                }
            }
            #endif
            .overlay(alignment: .topTrailing) {
                if isCompact, showsClassicChrome(isCompact: isCompact) {
                    HStack(spacing: 8) {
                        #if os(iOS)
                        SoundEffectsButton(
                            action: { showSoundEffects = true },
                            diameter: 36,
                            glyphSize: 14
                        )
                        #endif

                        Button {
                            withAnimation(AppAnimation.standard) {
                                showLyricsOnMobile.toggle()
                            }
                        } label: {
                            Image(systemName: showLyricsOnMobile ? "music.note" : "quote.bubble")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(showLyricsOnMobile ? Theme.accent : .white.opacity(0.85))
                                .frame(width: 36, height: 36)
                                .background(.white.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.pressable)
                    }
                    .padding(.top, 20)
                    .padding(.trailing, 20)
                }
            }
            #if os(iOS)
            .overlay {
                if settings.nowPlayingMode == .minimal && showQueueOnMobile {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { showQueueOnMobile = false }
                        .accessibilityLabel("关闭播放列表")
                        .accessibilityAddTraits(.isButton)
                }
            }
            #endif
        }
        #if os(macOS)
        // The window toolbar is hidden while this page is up, but SwiftUI keeps
        // reserving its safe area, which pushed the whole immersive layout —
        // close button included — a toolbar's height down from the window top.
        // iOS keeps its safe area: there the inset is the status bar / notch.
        .ignoresSafeArea()
        #endif
        .preferredColorScheme(.dark)
        #if os(iOS)
        .soundEffectsPresentation(
            isPresented: $showSoundEffects,
            settings: settings
        )
        .modifier(OfflinePlaybackAlert(player: player, onDownloads: { onOpenDestination(.downloaded) },
            enabled: player.showNowPlaying && !(settings.nowPlayingMode == .minimal && showQueueOnMobile)))
        .modifier(MeteredDownloadAlert(enabled: player.showNowPlaying && !(settings.nowPlayingMode == .minimal && showQueueOnMobile)))
        #endif
        #if os(iOS)
        .task(id: currentArtworkURL) {
            await loadArtwork()
        }
        #endif
        #if os(iOS)
        .onAppear {
            // 进播放页先给大封面：沉浸模式的主角是封面，用户想看歌词
            // 再点一下（或上滑）进去。以前一进来就是歌词，等于跳过了封面。
            //
            // 只在本次打开时做一次。从歌词页点进专辑、再返回时 onAppear
            // 会重新触发，若无条件复位，用户会看到歌词页莫名其妙变回
            // 大封面。
            guard !preparedEntryState else { return }
            preparedEntryState = true
            showLyricsOnMobile = false
            showQueueOnMobile = false
        }
        .onDisappear {
            // 只有播放页真的关闭（不是被 push 的页面盖住）才清掉标记，
            // 下次打开仍然从大封面开始。
            if !player.showNowPlaying { preparedEntryState = false }
        }
        .onChange(of: settings.nowPlayingMode) { _ in
            showLyricsOnMobile = false
            showQueueOnMobile = false
        }
        .onChange(of: player.currentTrack?.id) { _ in
            artworkSwipeOffset = 0
            if settings.nowPlayingMode == .minimal || settings.nowPlayingMode == .vinyl {
                showLyricsOnMobile = false
            }
        }
        #endif
        #if os(macOS)
        .onExitCommand {
            close()
        }
        #endif
    }

    private var hasLyricsColumn: Bool {
        if let lyrics = player.lyrics, !lyrics.isEmpty { return true }
        return player.lyrics == nil // still loading — keep layout stable
    }

    private func close() {
        #if os(iOS)
        if let dismissNowPlayingAction {
            dismissNowPlayingAction()
        } else {
            withAnimation(NowPlayingPresentationMetrics.presentationAnimation) {
                player.showNowPlaying = false
            }
        }
        #else
        player.showNowPlaying = false
        #endif
    }

    private func showsClassicChrome(isCompact: Bool) -> Bool {
        #if os(iOS)
        return !isCompact || settings.nowPlayingMode == .classic
        #else
        return true
        #endif
    }

    /// Collapse back to the browse UI. Shared by both platforms so the macOS
    /// layout can park it beside the window buttons (#128).
    private func collapseButton(diameter: CGFloat, glyphSize: CGFloat) -> some View {
        Button {
            close()
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: glyphSize, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: diameter, height: diameter)
                .background(.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(.pressable)
    }

    /// Jump straight to the line the song is on. Used when the view appears,
    /// where waiting for the next line change would leave the lyrics parked at
    /// the top. Scrolling is deferred a turn: the list has not laid out yet
    /// while `onAppear` runs, and `scrollTo` on an unlaid list does nothing.
    private func adoptCursor(proxy: ScrollViewProxy) {
        let index = lyricsCursor.activeIndex
        activeIndex = index
        guard let index else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(index, anchor: .center)
        }
    }

    // MARK: - Backdrop

    private var artworkImage: PlatformImage? {
        #if os(macOS)
        artworkStore.artwork
        #else
        loadedArtwork.image(for: currentArtworkURL)
        #endif
    }

    private var colors: ArtworkColors {
        #if os(macOS)
        artworkStore.colors
        #else
        artworkImage == nil ? .fallback : loadedArtworkColors
        #endif
    }

    /// 流体封面 + 沉浸竖屏：改用 MelismaStage 单画布，背景和歌词同层混色。
    private func usesFluidStage(isCompact: Bool) -> Bool {
        #if os(iOS)
        return isCompact
            && settings.playerBackgroundStyle == .fluidArtwork
            && settings.nowPlayingMode == .immersive
            && settings.lyricsEngine != .legacy
        #else
        return false
        #endif
    }

    private func backdrop(isCompact: Bool) -> some View {
        ZStack {
            switch settings.playerBackgroundStyle {
            case .flowingLight:
                NowPlayingFlowingLightBackground(
                    colors: colors,
                    songID: player.currentTrack?.id ?? 0,
                    isPlaying: player.isPlaying,
                    beatGrid: player.beatGrid,
                    progress: player.progress,
                    showsVignette: settings.showBeatVignette,
                    vignetteIntensity: settings.beatVignetteIntensity.scale
                )
                .animation(.easeInOut(duration: 0.8), value: colors)
            case .fluidArtwork:
                #if os(iOS)
                if usesFluidStage(isCompact: isCompact) {
                    // 流体 + 沉浸竖屏：背景和歌词走 MelismaStage 同一画布，
                    // 歌词的 plusLighter 才能和实时背景像素混色。
                    // 切到封面 / 播放队列时把歌词区域收成零矩形：Stage 画布
                    // 常驻绘制背景，单靠 contentOpacity 藏不干净间奏点等附加
                    // 图层（旧版是直接移除歌词列视图），零矩形会被 GPU 裁掉。
                    let lyricsActive = showLyricsOnMobile && !showQueueOnMobile
                    MelismaLyricsStageBackdrop(
                        artwork: artworkImage?.cgImage,
                        lyricsFrame: lyricsActive ? fluidStageLyricsFrame : .zero,
                        bottomInset: fluidLyricsAppliedInset,
                        active: lyricsActive,
                        onUserScroll: handleLyricsScroll,
                        onUserScrollEnded: { fluidLyricsDragging = false }
                    )
                } else {
                // 只垫一层纯黑，不再叠封面渐变：底下的渐变色会让流体
                // 看起来发灰，也不参与歌词混色。纯黑只负责挡住 Metal
                // 首帧和切歌交叉淡入时的透明，不改变流体的颜色。
                ZStack {
                    Color.black
                    if let cgImage = artworkImage?.cgImage {
                        // 上游 MelismaBackground 的音频响应：逐帧从 AudioSpectrum
                        // 拉四个频段（60-250 / 250-800 / 800-2.5k / 2.5k-8k），
                        // 驱动背景呼吸缩放和色彩起伏；不放进 @State 避免每帧重建视图。
                        MelismaBackdropView(
                            artwork: cgImage,
                            isPlaying: player.isPlaying,
                            audioEnergyProvider: {
                                let spectrum = AudioSpectrum.shared
                                return BackdropAudioEnergy(
                                    bass: spectrum.level(at: 0),
                                    lowMid: spectrum.level(at: 1),
                                    midHigh: spectrum.level(at: 2),
                                    presence: spectrum.level(at: 3)
                                )
                            }
                        )
                    }
                    LinearGradient(
                        colors: [.black.opacity(0.10), .black.opacity(0.30)],
                        startPoint: .top, endPoint: .bottom
                    )
                }
                }
                #else
                artworkGradientFallback
                #endif
            case .artworkGradient:
                artworkGradientFallback
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: colors)
    }

    /// 取不到封面时的底：原来的封面渐变。
    private var artworkGradientFallback: some View {
        ZStack {
            LinearGradient(
                colors: [colors.primary, colors.secondary],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [.white.opacity(0.12), .clear],
                center: .topLeading, startRadius: 0, endRadius: 700
            )
            LinearGradient(
                colors: [.clear, .black.opacity(0.35)],
                startPoint: .top, endPoint: .bottom
            )
        }
    }

    #if os(iOS)
    private var currentArtworkURL: URL? {
        player.currentTrack?.album.picUrl?.resizedImageURL(768)
    }

    private func loadArtwork() async {
        loadedArtworkColors = .fallback
        guard let urlString = player.currentTrack?.album.picUrl,
              let url = currentArtworkURL else {
            loadedArtwork = CachedImageState()
            return
        }
        loadedArtwork = CachedImageState(url: url)
        let image = await ImageCache.shared.image(for: url) { preview in
            applyArtwork(preview, for: url, cacheKey: urlString)
        }
        if let image { applyArtwork(image, for: url, cacheKey: urlString) }
    }

    private func applyArtwork(_ image: PlatformImage, for url: URL, cacheKey: String) {
        guard !Task.isCancelled, currentArtworkURL == url else { return }
        loadedArtwork.finish(image, for: url)
        loadedArtworkColors = ArtworkPalette.extract(from: image, cacheKey: cacheKey)
    }
    #endif

    // MARK: - Layouts

    private func regularLayout(size: CGSize) -> some View {
        // Everything below the artwork needs ~300pt; shrink the artwork on
        // short displays (iPhone landscape) instead of clipping it.
        let artworkSize = max(120, min(340, size.width * 0.32, size.height - 300))
        // Cap the two-column band and centre it. Spreading each column to
        // `.infinity` across an ultra-wide display (iPad landscape, ~1368pt)
        // left the left column's content floating in an oversized half and a
        // wide blank gutter on the right (#62).
        let maxBandWidth: CGFloat = hasRegularRightColumn ? 1040 : 560
        return HStack(spacing: 0) {
            leftColumn(artworkSize: artworkSize)
                .frame(maxWidth: .infinity)
            if hasRegularRightColumn {
                regularRightColumn
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: maxBandWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 48)
        .padding(.vertical, size.height < 500 ? 24 : 40)
    }

    #if os(iOS)
    /// Full-screen karaoke page for iPhone landscape / iPad. The scrubber is
    /// deliberately absent: the sung line and its wipe own the middle of the
    /// screen, the track sits at the bottom-left and the transport at the
    /// bottom-right, over a slowly drifting artwork backdrop.
    private func landscapeImmersiveLayout(size: CGSize) -> some View {
        ZStack {
            AnimatedKaraokeBackdrop(
                image: artworkImage, colors: colors,
                // A full-screen blur redrawn 24 times a second is not worth it
                // while nothing moves or the queue covers the lyrics.
                isPaused: !player.isPlaying || showQueueOnMobile
            )

            VStack(spacing: 0) {
                landscapeUtilityRow
                    .padding(.top, 18)
                    .padding(.trailing, 24)

                Group {
                    if showQueueOnMobile {
                        CompactQueueContent()
                            .transition(.opacity)
                    } else {
                        // 横屏不再自绘一套 KTV 行：那套的扫光和配色都跟竖屏
                        // 的 MelismaKit 面板不一样，同一首歌横过来像换了个
                        // 播放器。这里直接用同一块面板，只把字号收小。
                        IOSImmersiveLyricsColumn(horizontal: true)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: 1000)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeInOut(duration: 0.2), value: showQueueOnMobile)

                HStack(alignment: .center, spacing: 14) {
                    landscapeNowPlayingMetadata
                    Spacer(minLength: 12)
                    landscapeTransportRow
                }
                .padding(.horizontal, 28)
                .padding(.bottom, max(16, size.height * 0.03))
            }
        }
    }

    private var landscapeUtilityRow: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)

            SoundEffectsButton(action: { showSoundEffects = true })

            circleButton(
                icon: "list.bullet", size: 15,
                tint: showQueueOnMobile ? Theme.accent : nil
            ) {
                withAnimation(AppAnimation.standard) {
                    showQueueOnMobile.toggle()
                }
            }
            .accessibilityLabel(showQueueOnMobile ? "关闭播放队列" : "显示播放队列")

            RoutePickerButton(diameter: 40, glyphSize: 16)
        }
    }

    private var landscapeNowPlayingMetadata: some View {
        HStack(spacing: 12) {
            artworkView(size: 52, shadowRadius: 10, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(player.currentTrack?.name ?? "")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if player.currentTrack?.fee == 1 {
                        VIPBadge()
                    }
                }
                if let track = player.currentTrack {
                    NowPlayingTrackDestinationLinks(
                        track: track,
                        font: .system(size: 12),
                        color: .white.opacity(0.62),
                        onOpenDestination: onOpenDestination
                    )
                    .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: 360, alignment: .leading)
    }

    private var landscapeTransportRow: some View {
        HStack(spacing: 14) {
            circleButton(icon: "backward.fill", size: 18) {
                player.previous()
            }
            .accessibilityLabel("上一首")

            playPauseButton(diameter: 50, glyphSize: 20)

            circleButton(icon: "forward.fill", size: 18) {
                player.next()
            }
            .accessibilityLabel("下一首")

            if let track = player.currentTrack {
                let liked = account.isLiked(track.id)
                Button {
                    Task { await account.toggleLike(trackID: track.id) }
                } label: {
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(liked ? Theme.accent : .white.opacity(0.85))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(liked ? "取消喜欢" : "喜欢")
            } else {
                // Keep the trailing slot so the transport never shifts.
                Color.clear.frame(width: 40, height: 40)
            }
        }
        .accessibilityIdentifier("landscapeTransportRow")
    }

    /// A continuously moving backdrop for the karaoke page: the blurred cover
    /// drifts and breathes while two artwork-tinted glows slide across it.
    ///
    /// `TimelineView` drives the phase rather than a `repeatForever`
    /// animation on `@State`: the artwork image arrives asynchronously, and an
    /// image inserted after the animation started inherited its end value and
    /// stayed still — the reported "动态背景不动".
    private struct AnimatedKaraokeBackdrop: View {
        let image: PlatformImage?
        let colors: ArtworkColors
        var isPaused = false

        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private static let cycle: TimeInterval = 18

        var body: some View {
            // Reduce Motion holds the backdrop at its rest pose instead of
            // redrawing a full-screen blur 24 times a second.
            TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion || isPaused)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let sway = reduceMotion ? 0 : sin(t * 2 * .pi / Self.cycle)
                let breathe = reduceMotion ? 0 : cos(t * 2 * .pi / (Self.cycle * 0.78))

                GeometryReader { geo in
                    ZStack {
                        LinearGradient(
                            colors: [colors.primary, colors.secondary],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )

                        if let image {
                            Image(platformImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(
                                    width: geo.size.width * 1.5,
                                    height: geo.size.height * 1.5
                                )
                                .blur(radius: 70)
                                .drawingGroup()
                                .rotationEffect(.degrees(2.5 * sway))
                                .scaleEffect(1.02 + 0.08 * breathe)
                                .offset(
                                    x: geo.size.width * 0.06 * sway,
                                    y: geo.size.height * 0.05 * breathe
                                )
                                .opacity(0.62)
                        }

                        RadialGradient(
                            colors: [colors.primary.opacity(0.55), .clear],
                            center: .center, startRadius: 0,
                            endRadius: geo.size.width * 0.75
                        )
                        .frame(width: geo.size.width * 1.2, height: geo.size.width * 1.2)
                        .offset(
                            x: -geo.size.width * 0.28 + 60 * sway,
                            y: -geo.size.height * 0.22 + 40 * breathe
                        )
                        .blendMode(.plusLighter)
                        .drawingGroup()

                        RadialGradient(
                            colors: [colors.secondary.opacity(0.5), .clear],
                            center: .center, startRadius: 0,
                            endRadius: geo.size.width * 0.7
                        )
                        .frame(width: geo.size.width, height: geo.size.width)
                        .offset(
                            x: geo.size.width * 0.3 - 50 * breathe,
                            y: geo.size.height * 0.25 - 30 * sway
                        )
                        .blendMode(.plusLighter)
                        .drawingGroup()

                        LinearGradient(
                            colors: [.black.opacity(0.16), .black.opacity(0.5)],
                            startPoint: .top, endPoint: .bottom
                        )
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                }
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
        }
    }
    #endif

    @ViewBuilder
    private func compactLayout(size: CGSize) -> some View {
        #if os(iOS)
        switch settings.nowPlayingMode {
        case .vinyl:
            vinylCompactLayout(size: size)
        case .classic:
            classicCompactLayout(size: size)
        case .immersive:
            immersiveCompactLayout(size: size)
        case .minimal:
            minimalCompactLayout(size: size)
        }
        #else
        switch settings.nowPlayingMode {
        case .vinyl:
            vinylCompactLayout(size: size)
        default:
            classicCompactLayout(size: size)
        }
        #endif
    }

    private func vinylCompactLayout(size: CGSize) -> some View {
        let discDimension = min(size.width - 64, size.height * 0.42, 320)
        let showsVinyl = !showLyricsOnMobile && !showQueueOnMobile

        return VStack(spacing: 0) {
            #if os(iOS)
            Color.clear.frame(
                height: NowPlayingPresentationMetrics.immersiveHeaderTopInset
            )

            CompactTrackHeader(
                showsExpandedArtwork: showsVinyl,
                onOpenDestination: onOpenDestination
            )
                .padding(.bottom, 10)
            #else
            Spacer().frame(height: 30)
            trackMetaView
                .padding(.bottom, 10)
            #endif

            ZStack {
                if showsVinyl {
                    VStack(spacing: 12) {
                        Spacer(minLength: 4)

                        VinylTurntableView(
                            artworkImage: artworkImage,
                            isPlaying: player.isPlaying,
                            trackId: player.currentTrack?.id,
                            size: discDimension,
                            onTap: {
                                withAnimation(AppAnimation.standard) {
                                    showLyricsOnMobile = true
                                }
                            },
                            onNextTrack: {
                                player.next()
                            },
                            onPreviousTrack: {
                                player.previous()
                            }
                        )
                        .accessibilityIdentifier("vinylTurntable")

                        Spacer(minLength: 0)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                } else if showQueueOnMobile {
                    #if os(iOS)
                    CompactQueueContent()
                        .transition(.opacity)
                    #else
                    lyricsColumn
                        .transition(.opacity)
                    #endif
                } else {
                    #if os(iOS)
                    // 不要在这里再包一层 onTapGesture：它和渲染器自己的
                    // 「点行跳转」抢手势，用户点歌词想跳到那一句，结果要么
                    // 被外层当成「收起歌词」，要么两边都不响应。
                    // 收起歌词用顶部的封面小图（collapseImmersiveArtwork）。
                    IOSImmersiveLyricsColumn()
                        .transition(.opacity.combined(with: .scale(scale: 1.05)))
                    #else
                    lyricsColumn
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(AppAnimation.standard) {
                                showLyricsOnMobile = false
                            }
                        }
                        .transition(.opacity.combined(with: .scale(scale: 1.05)))
                    #endif
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            #if os(iOS)
            immersiveControls
            #else
            VStack(spacing: 12) {
                NowPlayingScrubber()
                    .padding(.horizontal, 24)
                controls()
            }
            .padding(.bottom, 24)
            #endif
        }
        .frame(width: max(size.width - 64, 0))
        .padding(.horizontal, 32)
    }

    private func classicCompactLayout(size: CGSize) -> some View {
        let artworkDim = min(size.width - 64, size.height * 0.38, 300)
        return VStack(spacing: 20) {
            Spacer().frame(height: 44)
            if showLyricsOnMobile {
                lyricsColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                VStack(spacing: 20) {
                    artworkView(size: artworkDim)
                    trackMetaView
                    MiniLyricsView {
                        withAnimation(AppAnimation.standard) {
                            showLyricsOnMobile = true
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .transition(.opacity)
            }
            VStack(spacing: 12) {
                NowPlayingScrubber()
                    .padding(.horizontal, 24)
                controls()
            }
            .padding(.bottom, 24)
        }
        .padding(.horizontal, 16)
    }

    #if os(iOS)
    private func immersiveCompactLayout(size: CGSize) -> some View {
        // 封面尺寸固定，和歌词是否显示无关：藏歌词只是少渲染一块，
        // 不重排版面，否则控制栏和封面会一起跳。
        let horizontalPadding: CGFloat = 32
        let contentWidth = max(size.width - horizontalPadding * 2, 0)
        let artworkDimension = min(contentWidth, size.height * 0.40, 330)
        let showsExpandedArtwork = !showLyricsOnMobile && !showQueueOnMobile

        return VStack(spacing: 0) {
            Color.clear.frame(
                height: NowPlayingPresentationMetrics.immersiveHeaderTopInset
            )

            CompactTrackHeader(
                showsExpandedArtwork: showsExpandedArtwork,
                onOpenDestination: onOpenDestination,
                onTapArtwork: collapseImmersiveArtwork
            )
            .padding(.bottom, 14)

            ZStack {
                immersiveArtworkContent(artworkDimension: artworkDimension)
                    // 控制栏是浮层，封面内容区让出同样高度，展开的大封面
                    // 不会被进度条 / 播放键压住。
                    .padding(.bottom, immersiveChromeHeight)
                    .opacity(showsExpandedArtwork ? 1 : 0)
                    .allowsHitTesting(showsExpandedArtwork)
                    .accessibilityHidden(!showsExpandedArtwork)

                if showQueueOnMobile {
                    CompactQueueContent()
                        .padding(.bottom, immersiveChromeHeight + 12)
                        .transition(.opacity)
                } else if usesFluidStage(isCompact: true) {
                    // 流体 + 沉浸竖屏走 MelismaStage：歌词由 stage 画在背景画布上，
                    // 这里只占位并上报歌词区域的全局矩形（stage 的 lyricsFrame）。
                    // 歌词来源角标与空态仍由 SwiftUI 叠在占位上（它们不属于
                    // Melisma 画布，之前整块歌词列被替换成 Color.clear 后丢了）。
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { proxy in
                            // 只记录内容区的原始全局矩形；横向铺满全屏、底部让开
                            // 控制栏的换算放在 fluidStageLyricsFrame 里随状态实时算，
                            // 不能写进 transform 闭包——闭包捕获的 inset 变化时
                            // onGeometryChange 不会重算，导致渐隐和让位失效。
                            proxy.frame(in: .global)
                        } action: { frame in
                            if fluidLyricsFrame != frame { fluidLyricsFrame = frame }
                        }
                        .overlay(alignment: .topTrailing) {
                            if showLyricsOnMobile {
                                LyricSourceBadge()
                                    .padding(.top, 4)
                                    .padding(.trailing, 6)
                            }
                        }
                        .overlay {
                            if showLyricsOnMobile, !fluidStageHasLyrics {
                                GeometryReader { proxy in
                                    fluidStageEmptyState(viewportHeight: proxy.size.height)
                                }
                            }
                        }
                        .allowsHitTesting(showLyricsOnMobile && !fluidStageHasLyrics)
                } else {
                    IOSImmersiveLyricsColumn(
                        chromeHidden: !showsImmersiveControls,
                        active: showLyricsOnMobile,
                        bottomInset: immersiveChromeHeight,
                        onUserScroll: handleLyricsScroll,
                        // 点歌词只跳句，不再顺带唤出控制栏：控制栏的
                        // 出现会改变歌词区高度，和刚起跳的弹簧抢布局。
                        onLyricTap: nil)
                        // 歌词视口不再随控制栏收起/展开改变高度：控制栏
                        // 改成浮层，底部渐隐区由 `bottomInset` 计算。尺寸
                        // 恒定，渲染器就不会逐帧重排上百行歌词。
                        // 歌词位置统一由「播放页功能 → 播放歌词位置」控制
                        // （alignPosition）；这里不再叠加第二层整体偏移。
                        .opacity(showLyricsOnMobile ? 1 : 0)
                        // 封面缩小是 0.42s 的 frame 动画，歌词如果同一帧淡入，
                        // 两套重活叠在一起会明显卡、还会互相透出重影。等封面
                        // 完全缩完再让歌词出来（退出时立刻淡出，不拖延）。
                        .animation(
                            .easeOut(duration: 0.20).delay(showLyricsOnMobile ? 0.42 : 0),
                            value: showLyricsOnMobile
                        )
                        .allowsHitTesting(showLyricsOnMobile)
                        .accessibilityHidden(!showLyricsOnMobile)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            // MeloX 式：控制栏浮在内容上方，不占歌词高度；收起时
            // 进度条 / 播放键 / 功能键三层错峰下滑淡出，歌词视口
            // 全程不变，既不会重排，也不会在底部空出一块。
            .overlay(alignment: .bottom) {
                immersiveControls
                    .padding(.bottom, 12)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        // 控制栏本体只有两百多点高。测量偶尔会把整块内容
                        // 的高度带进来（歌词渐隐区被撑到半屏、提示跟着跑到
                        // 歌词中间就是它干的），这里夹住上限。
                        immersiveChromeHeight = min(height, 260)
                    }
                    .allowsHitTesting(
                        showsImmersiveControls || !immersiveAutoHidesChrome)
                    .accessibilityHidden(
                        !(showsImmersiveControls || !immersiveAutoHidesChrome))
            }
            // 控制栏收起后，底部渐隐区整块就是唤醒区：点一下控制栏
            // 原地分层滑回来。刚收起的前 3 秒在这里浮一条呼吸提示，
            // 提示可在「播放页功能」里关掉，但点击唤醒始终有效。
            .overlay(alignment: .bottom) {
                if immersiveAutoHidesChrome, !showsImmersiveControls {
                    chromeWakeCatcher
                        .transition(.opacity)
                }
            }
        }
        .frame(width: contentWidth)
        .padding(.horizontal, horizontalPadding)
        .sheet(isPresented: $showsImmersiveComments) {
            if let track = player.currentTrack {
                // 播放页固定深色，评论弹窗跟着深色，展开到 large 才不会白底。
                SongCommentsView(track: track, scheme: .dark)
            }
        }
        // 空白处不再响应「点两下唤出控制栏」：那条手势会把歌词自己的
        // 单点跳句拖慢，而且随手一点就容易误触。唤出只保留下滑歌词
        // 或点底部的唤醒区。
        // 每次交互把 activity 加一，task 重排 5 秒倒计时。
        .task(id: immersiveActivity) {
            guard immersiveAutoHidesChrome, showsImmersiveControls else { return }
            // 先等歌词真的上屏，才开始算 5 秒；没词的时候控制栏不动。
            // 不能只看 `player.lyrics`：Apple Music 这类只有 TTML 的歌曲，
            // 基准 LRC 可能是空的，歌词由 `lyricTTML` 单独送进渲染器，
            // 只盯着 `lyrics` 会永远卡在等待里，控制栏就再也不收起了。
            while (player.lyrics?.isEmpty ?? true) && player.lyricTTML == nil {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, immersiveAutoHidesChrome else { return }
            }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, immersiveAutoHidesChrome, showsImmersiveControls else { return }
            // 音效面板开着说明用户还在操作：这次不收，关闭面板后重新计时。
            guard !showSoundEffects else { return }
            hideImmersiveControls()
        }
        // 歌词上屏 / 被清掉时重排一次倒计时。
        .onChange(of: player.lyricsPhase) { phase in
            guard immersiveAutoHidesChrome, showsImmersiveControls else { return }
            if phase == .loaded { immersiveActivity &+= 1 }
        }
        .onChange(of: showLyricsOnMobile) { shown in
            if shown {
                revealImmersiveControls()
            } else {
                showsImmersiveControls = true
                dismissChromeWakeHint()
            }
        }
        .onChange(of: settings.showsChromeWakeHint) { enabled in
            if !enabled { dismissChromeWakeHint() }
        }
        .onChange(of: settings.autoHideImmersiveControls) { enabled in
            if !enabled {
                showsImmersiveControls = true
                dismissChromeWakeHint()
            }
        }
        // 均衡器面板打开期间视为持续操作：不参与倒计时，关闭后重新计时。
        .onChange(of: showSoundEffects) { open in
            guard immersiveAutoHidesChrome else { return }
            if open {
                immersiveActivity &+= 1
            } else {
                revealImmersiveControls()
            }
        }
        .onChange(of: settings.nowPlayingMode) { mode in
            if mode != .immersive { showsImmersiveControls = true }
        }
        .onChange(of: showQueueOnMobile) { shown in
            if !shown { revealImmersiveControls() } else { showsImmersiveControls = true }
        }
        .onChange(of: showsImmersiveControls) { _ in syncFluidStageInset() }
        .onChange(of: immersiveChromeHeight) { _ in syncFluidStageInset() }
        .onChange(of: fluidLyricsDragging) { dragging in
            if !dragging { syncFluidStageInset() }
        }
        .overlayPreferenceValue(ImmersiveArtworkFramePreferenceKey.self) { frames in
            GeometryReader { proxy in
                if let compactAnchor = frames[.compact],
                   let expandedAnchor = frames[.expanded] {
                    let compactFrame = proxy[compactAnchor]
                    let expandedFrame = proxy[expandedAnchor]
                    let targetFrame = showsExpandedArtwork ? expandedFrame : compactFrame
                    let targetCenterX = showsExpandedArtwork
                        ? size.width / 2
                        : compactFrame.midX

                    immersiveArtworkSurface(isExpanded: showsExpandedArtwork)
                        .frame(width: targetFrame.width, height: targetFrame.height)
                        .position(
                            x: targetCenterX,
                            y: targetFrame.midY + (
                                showsExpandedArtwork
                                    ? CGFloat(settings.immersiveArtworkOffset)
                                    : 0
                            )
                        )
                        .offset(x: showsExpandedArtwork ? artworkSwipeOffset : 0)
                        .accessibilityIdentifier("immersiveArtwork")
                }
            }
            .allowsHitTesting(false)
        }
        // 调节面板浮在顶部：不遮底下的控制栏，拖动时能直接看到它移动。
        .overlay(alignment: .top) {
            if showsControlsTuner {
                controlsTunerPanel
                    .padding(.top, 54)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    /// The volume panel, above the button that opened it, over a clear
    /// catcher that covers the page: a tap anywhere else only closes it.
    @ViewBuilder
    private func volumeLayer(buttonAnchor: Anchor<CGRect>?) -> some View {
        if let buttonAnchor {
            GeometryReader { proxy in
                let button = proxy[buttonAnchor]
                // 图标排在沉浸页会整体下移，anchor 是布局位置、不跟着走，
                // 这里补上同样的位移，否则音量面板会浮在按钮上方一截。
                let secondaryShift = settings.nowPlayingMode == .immersive
                    ? CGFloat(settings.immersiveControlsOffset)
                    : 0
                ZStack(alignment: .topLeading) {
                    if showsVolumeControl {
                        Color.clear
                            .contentShape(Rectangle())
                            .ignoresSafeArea()
                            .onTapGesture(perform: closeVolumeControl)
                            .accessibilityHidden(true)
                    }

                    Color.clear
                        .frame(width: button.width, height: button.height)
                        .overlay(alignment: .bottom) {
                            if showsVolumeControl {
                                CompactVolumePopover()
                                    .offset(y: -button.height)
                                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
                            }
                        }
                        .position(x: button.midX, y: button.midY + secondaryShift)
                }
                // 音量浮层里的滑杆拖动也算控制栏操作，别拖到一半被收走。
                .simultaneousGesture(immersiveInteractionGestures())
            }
        }
    }

    private func closeVolumeControl() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            showsVolumeControl = false
        }
    }

    /// 控制栏位置读数：「默认」「上移 20」「下移 35」。
    /// 基准是设置里的默认下移量，不是 0——0 只是坐标系原点。
    private var controlsOffsetLabel: String {
        let value = settings.immersiveControlsOffset - SettingsManager.immersiveControlsDefaultOffset
        if abs(value) < 1 { return "默认" }
        return value < 0 ? "上移 \(Int(-value.rounded()))" : "下移 \(Int(value.rounded()))"
    }

    /// 控制栏位置调节面板：拖动时底部控制栏实时跟着上下走。
    private var controlsTunerPanel: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text("控制栏位置")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Text(controlsOffsetLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
                Button("完成") {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showsControlsTuner = false
                    }
                }
                .font(.caption.weight(.semibold))
            }
            HStack(spacing: 10) {
                Image(systemName: "arrow.up")
                    .font(.caption2.weight(.bold))
                Slider(
                    value: $settings.immersiveControlsOffset,
                    in: SettingsManager.immersiveControlsOffsetRange
                )
                .tint(.white)
                Image(systemName: "arrow.down")
                    .font(.caption2.weight(.bold))
            }
            HStack {
                Button("复位") {
                    settings.immersiveControlsOffset = SettingsManager.immersiveControlsDefaultOffset
                }
                .font(.caption)
                Spacer(minLength: 0)
                Text("默认即为推荐位置")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 20)
    }

    /// 只有「沉浸模式 + 竖屏 + 正在看歌词」才自动收起；黑胶、经典布局、
    /// 横屏都不参与。
    private var immersiveAutoHidesChrome: Bool {
        settings.nowPlayingMode == .immersive
            && settings.autoHideImmersiveControls
            && showLyricsOnMobile && !showQueueOnMobile
    }

    private func revealImmersiveControls() {
        guard immersiveAutoHidesChrome else { return }
        lyricsScrollUpAccum = 0
        dismissChromeWakeHint()
        // 歌词底部渐隐区和唤醒区的显隐跟着一起过渡；三层控制栏
        // 各自的位移/透明度由层内的 `.animation` 接管，不会叠加。
        withAnimation(.easeInOut(duration: 0.24)) {
            showsImmersiveControls = true
        }
        immersiveActivity &+= 1
    }

    /// 控制栏交互重排倒计时。拖动（进度条 / 音量滑杆）的 onChanged 是
    /// 高频事件，节流到 0.5 秒一次，避免 task 被拖动手势反复重建。
    private func noteImmersiveInteraction() {
        let now = Date()
        guard now.timeIntervalSince(lastControlInteraction) > 0.5 else { return }
        lastControlInteraction = now
        immersiveActivity &+= 1
    }

    /// 控制栏上的任何触摸（拖进度条、拖音量、点均衡器 / 隔空播放 /
    /// 播放键）都重排自动隐藏倒计时：正在操作绝不消失，松手后重新等 5 秒。
    private func immersiveInteractionGestures() -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in noteImmersiveInteraction() }
            .onEnded { _ in immersiveActivity &+= 1 }
    }

    private func hideImmersiveControls() {
        guard immersiveAutoHidesChrome, showsImmersiveControls else { return }
        // 分层收起的动画由每层自己的 `.animation` 驱动，这里只切状态；
        // 外层这一下是为了让歌词底部渐隐区和唤醒区一起过渡。
        withAnimation(.easeInOut(duration: 0.24)) {
            showsImmersiveControls = false
        }
        scheduleChromeWakeHint()
    }

    /// 收起后 3 秒的呼吸提示；关闭设置只是不显示提示，唤醒区仍可点。
    private func scheduleChromeWakeHint() {
        guard settings.showsChromeWakeHint else { return }
        chromeWakeHintGeneration &+= 1
        let generation = chromeWakeHintGeneration
        showsChromeWakeHint = true
        // 先置 false，等提示真正挂上去后再打开呼吸动画，否则
        // repeatForever 的初值在插入时就已到位，不会开始循环。
        chromeWakeHintBreathing = false
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, generation == chromeWakeHintGeneration else { return }
            withAnimation(.easeOut(duration: 0.3)) {
                showsChromeWakeHint = false
            }
            chromeWakeHintBreathing = false
        }
    }

    private func dismissChromeWakeHint() {
        chromeWakeHintGeneration &+= 1
        showsChromeWakeHint = false
        chromeWakeHintBreathing = false
    }

    /// 流体 Stage 路径实际传给 stage 的歌词区域：横向铺满全屏（左右各 32pt
    /// 边距折算进歌词内边距，避免 GPU 在内容区边界裁字），控制栏可见时底边
    /// 抬到控制栏上沿，让歌词在进度条上方淡出。
    private var fluidStageLyricsFrame: CGRect? {
        guard let base = fluidLyricsFrame else { return nil }
        var frame = base
        let sideInset: CGFloat = 32
        frame.origin.x -= sideInset
        frame.size.width += sideInset * 2
        frame.size.height = max(1, frame.height - fluidLyricsAppliedInset)
        return frame
    }

    /// 流体 Stage 路径下播放器手上有歌词（行级或 TTML 任一份）。
    private var fluidStageHasLyrics: Bool {
        player.lyrics?.isEmpty == false || player.lyricTTML != nil
    }

    /// Stage 路径没有歌词列视图，空态 / 纯音乐 / 加载中的占位要自己画。
    @ViewBuilder
    private func fluidStageEmptyState(viewportHeight: CGFloat) -> some View {
        let offset = viewportHeight * 0.30 - viewportHeight / 2
        if player.lyrics?.isInstrumental == true {
            VStack(spacing: 10) {
                Image(systemName: "music.quarternote.3")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.white.opacity(0.4))
                Text("纯音乐，请欣赏")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(y: offset)
        } else if player.lyricsPhase == .empty {
            VStack(spacing: 14) {
                Image(systemName: "text.quote")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.white.opacity(0.35))
                Text("暂无歌词")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.6))
                Button {
                    player.retryLyrics()
                } label: {
                    Text("重试")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.12), in: Capsule())
                        .foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(y: offset)
        } else {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(y: offset)
        }
    }

    /// 控制栏显隐/高度变化后同步 Stage 歌词区域底部让开的高度。
    /// 拖动中不执行：拖动时改 lyricsFrame 高度会中断惯性滚动，等松手再同步。
    private func syncFluidStageInset() {
        // 拖动歌词期间不改 lyricsFrame 高度：MelismaKit 在尺寸变化时会
        // 中断拖动/惯性滚动。等松手（fluidLyricsDragging 变 false）再同步；
        // 自动收起/点击唤出等非拖动场景立即同步，渐隐跟着控制栏一起动。
        guard !fluidLyricsDragging else { return }
        let desired = showsImmersiveControls ? min(max(immersiveChromeHeight, 0), 260) : 0
        if abs(desired - fluidLyricsAppliedInset) > 0.5 {
            fluidLyricsAppliedInset = desired
        }
    }

    /// 手指向上滑（delta < 0，往后面的歌词翻）→ 收起；向下滑 → 唤出。
    private func handleLyricsScroll(_ delta: CGFloat) {
        if !fluidLyricsDragging { fluidLyricsDragging = true }
        guard immersiveAutoHidesChrome else { return }
        if delta > 2 {
            revealImmersiveControls()
        } else if delta < -2 {
            lyricsScrollUpAccum += -delta
            if lyricsScrollUpAccum > 24 {
                lyricsScrollUpAccum = 0
                hideImmersiveControls()
            }
        }
    }

    private var immersiveControls: some View {
        // MeloX 式分层错峰：进度条滑得最远、播放键居中、功能键最近，
        // 显示/收起各有自己的延迟，整块不再做弹簧位移。
        let visible = showsImmersiveControls || !immersiveAutoHidesChrome
        return VStack(spacing: 17) {
            immersiveChromeLayer(.progress, visible: visible) {
                NowPlayingScrubber()
            }
            immersiveChromeLayer(.transport, visible: visible) {
                CompactTransportControls()
            }
            immersiveChromeLayer(.secondary, visible: visible) {
                CompactSecondaryControls(
                    showsVolumeControl: $showsVolumeControl,
                    showsLyrics: showLyricsOnMobile,
                    showsQueue: showQueueOnMobile,
                    canOpenComments: player.currentTrack.map {
                        SongCommentsMenuButton.isAvailable(for: $0)
                    } ?? false,
                    onToggleLyrics: toggleImmersiveLyrics,
                    onToggleQueue: toggleImmersiveQueue,
                    onOpenComments: { showsImmersiveComments = true },
                    onOpenSoundEffects: { showSoundEffects = true }
                )
                // 设置里的「底部按钮位置」只针对最下面这排功能按钮，
                // 而且只在沉浸页生效：进度条和播放键保持固定，不然整块
                // 控制区一起飘；黑胶页沿用原来的位置。
                .offset(
                    y: settings.nowPlayingMode == .immersive
                        ? CGFloat(settings.immersiveControlsOffset)
                        : 0
                )
                .accessibilityIdentifier("immersiveSecondaryControls")
            }
        }
        .padding(.top, 14)
        // 页面忽略了安全区。留出 16pt 正好压住 Home Indicator 上方那点空隙：
        // 再多留就会像悬在半空，再少就会被指示条切到。
        // 从 2 加到 16，整条控制栏（进度条 / 播放键 / 最下面五个按钮）一起上移。
        .padding(.bottom, 16)
        // 控制栏先拿高度：歌词那层再怎么长也不能把它挤出屏幕。
        .layoutPriority(1)
        // 整块控制栏都要吃触摸，包括层与层之间的空隙、进度条两侧的
        // 空白。以前只有实际控件参与命中测试，点在空白处会穿透到后面
        // 的歌词上，直接把歌跳走。
        .contentShape(Rectangle())
        .simultaneousGesture(immersiveInteractionGestures())
        .accessibilityIdentifier("immersiveControls")
    }

    private func immersiveChromeLayer<Content: View>(
        _ layer: ImmersiveChromeLayer,
        visible: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .offset(y: visible ? 0 : layer.hiddenOffset)
            .opacity(visible ? 1 : 0)
            .animation(
                .smooth(duration: 0.24)
                    .delay(visible ? layer.showDelay : layer.hideDelay),
                value: visible
            )
    }

    /// 控制栏收起后的底部唤醒区：只覆盖歌词最底下那条渐隐带（视图高度
    /// 的 96%–98.5% 已经淡到看不见），几十点高，点歌词本体不会误触。
    /// 以前是 180pt，把还能看见的歌词也罩住了，点歌词等于点唤醒区。
    private var chromeWakeCatcher: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .contentShape(Rectangle())
            .onTapGesture { revealImmersiveControls() }
            .overlay {
                if settings.showsChromeWakeHint, showsChromeWakeHint {
                    Text("轻点显示控制栏")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            .white.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .transition(.opacity)
                        .opacity(chromeWakeHintBreathing ? 0.45 : 1)
                        .animation(
                            .easeInOut(duration: 1.15).repeatForever(autoreverses: true),
                            value: chromeWakeHintBreathing)
                        .onAppear { chromeWakeHintBreathing = true }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel("显示控制栏")
            .accessibilityAddTraits(.isButton)
    }

    private func immersiveArtworkContent(artworkDimension: CGFloat) -> some View {
        VStack(spacing: 18) {
            Spacer(minLength: 12)
            Color.clear
                .frame(width: artworkDimension, height: artworkDimension)
                // 封面本体画在上面那层 matched-geometry overlay 里（不接收点击），
                // 上下位置也在那一层加偏移：这里的 `.offset` 只影响渲染，
                // anchor 取到的仍是布局 frame，加了也不会让封面动。
                // 手势只能挂在这块同尺寸的占位上：左右滑切歌，上下拖调位置。
                .contentShape(Rectangle())
                // 大封面状态下点一下封面 → 直接进歌词页；拖动（≥12pt）
                // 仍走切歌手势，两者不冲突。
                .onTapGesture { showImmersiveLyrics() }
                .accessibilityLabel("显示歌词")
                .accessibilityAddTraits(.isButton)
                .gesture(artworkGesture(width: artworkDimension))
                .anchorPreference(
                    key: ImmersiveArtworkFramePreferenceKey.self,
                    value: .bounds
                ) { [.expanded: $0] }
            Spacer(minLength: 12)
        }
    }

    /// 大封面手势：左右拖动切歌，纵向一概不管。
    ///
    /// 封面位置只在设置里用滑杆调，页面上不接纵向拖动——一张封面能被
    /// 手指推来推去很怪，也和页面本身的上下滑动抢手势。
    private func artworkGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let dx = value.translation.width
                guard abs(dx) > abs(value.translation.height) else { return }
                artworkSwipeOffset = dx
            }
            .onEnded { value in
                let dx = value.translation.width
                let isHorizontal = abs(dx) > abs(value.translation.height)
                if isHorizontal {
                    let threshold = max(56, width * 0.22)
                    if abs(dx) > threshold {
                        if dx < 0 {
                            player.next()
                        } else {
                            player.previous()
                        }
                    }
                }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                    artworkSwipeOffset = 0
                }
            }
    }

    private func immersiveArtworkSurface(isExpanded: Bool) -> some View {
        Group {
            if let artworkImage {
                Image(platformImage: artworkImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    // 动态封面只在展开的大封面显示；进歌词页立即回到静态图，
                    // 回到大封面 1 秒后再恢复。手势都在占位层，视频不接收点击。
                    .overlay {
                        AnimatedArtwork(
                            isActive: isExpanded,
                            cornerRadius: isExpanded ? 18 : 12)
                            .allowsHitTesting(false)
                    }
            } else {
                Rectangle()
                    .fill(.white.opacity(isExpanded ? 0.06 : 0.1))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: isExpanded ? 48 : 18, weight: .light))
                            .foregroundStyle(.white.opacity(isExpanded ? 0.3 : 0.45))
                    }
            }
        }
        .clipShape(
            RoundedRectangle(
                cornerRadius: isExpanded ? 18 : 12,
                style: .continuous
            )
        )
        // 阴影参数不参与动画：radius 在 36↔10 之间变化时，Core Animation
        // 每一帧都要重算高斯模糊，是这次缩放里最贵的一笔。固定在中间值，
        // 只让颜色深浅随尺寸走。
        .shadow(color: .black.opacity(isExpanded ? 0.38 : 0.24), radius: 18, y: 8)
        // 让圆角 + 阴影先在离屏合成好，缩放时只搬运纹理，不重绘封面本身。
        .compositingGroup()
    }

    private func toggleImmersiveLyrics() {
        withAnimation(ImmersiveArtworkTransition.animation) {
            if showQueueOnMobile {
                showQueueOnMobile = false
                showLyricsOnMobile = true
            } else {
                showLyricsOnMobile.toggle()
            }
        }
    }

    private func showImmersiveLyrics() {
        withAnimation(ImmersiveArtworkTransition.animation) {
            showQueueOnMobile = false
            showLyricsOnMobile = true
        }
    }

    /// Tapping the top-left cover while lyrics/queue are up returns to the
    /// expanded artwork — the Apple Music gesture requested in #50. Idempotent,
    /// so a tap while already expanded is a harmless no-op.
    private func collapseImmersiveArtwork() {
        guard showLyricsOnMobile || showQueueOnMobile else { return }
        withAnimation(ImmersiveArtworkTransition.animation) {
            showLyricsOnMobile = false
            showQueueOnMobile = false
        }
    }

    private func toggleImmersiveQueue() {
        withAnimation(ImmersiveArtworkTransition.animation) {
            showQueueOnMobile.toggle()
        }
    }

    private func minimalCompactLayout(size: CGSize) -> some View {
        let contentWidth = max(size.width - 64, 0)
        let artworkDimension = min(contentWidth, size.height * 0.52, 378)

        return VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Color.clear
                MinimalTrackInfoRow(
                    onOpenDestination: onOpenDestination,
                    onOpenSoundEffects: { showSoundEffects = true },
                    metadataOnly: true
                )
                    .padding(.top, NowPlayingPresentationMetrics.immersiveHeaderTopInset)
                    .opacity(showLyricsOnMobile ? 1 : 0)
                    .accessibilityHidden(!showLyricsOnMobile)
            }
            .frame(height: 90)

            ZStack(alignment: .top) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleMinimalLyrics)

                artworkView(size: artworkDimension)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleMinimalLyrics)
                    .accessibilityIdentifier("immersiveArtwork")
                    .accessibilityLabel("显示歌词")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { toggleMinimalLyrics() }
                    .opacity(showLyricsOnMobile ? 0 : 1)
                    .allowsHitTesting(!showLyricsOnMobile)

                IOSMinimalLyricsColumn {
                    showLyricsOnMobile = false
                }
                .opacity(showLyricsOnMobile ? 1 : 0)
                .allowsHitTesting(showLyricsOnMobile)
                .accessibilityHidden(!showLyricsOnMobile)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .simultaneousGesture(
                minimalDismissGesture,
                including: showLyricsOnMobile ? .none : .all
            )
            .padding(.bottom, 20)

            minimalControls
        }
        .frame(width: contentWidth)
        .padding(.horizontal, 32)
        .padding(.bottom, 32)
        .animation(.easeInOut(duration: 0.22), value: showLyricsOnMobile)
    }

    private var minimalControls: some View {
        VStack(spacing: 22) {
            ZStack {
                MinimalTrackInfoRow(
                    onOpenDestination: onOpenDestination,
                    onOpenSoundEffects: { showSoundEffects = true }
                )
                    .opacity(showLyricsOnMobile ? 0 : 1)
                    .allowsHitTesting(!showLyricsOnMobile)
                    .accessibilityHidden(showLyricsOnMobile)
                MinimalTrackInfoRow(
                    onOpenDestination: onOpenDestination,
                    onOpenSoundEffects: { showSoundEffects = true },
                    actionsOnly: true
                )
                    .opacity(showLyricsOnMobile ? 1 : 0)
                    .allowsHitTesting(showLyricsOnMobile)
                    .accessibilityHidden(!showLyricsOnMobile)
            }
            .frame(height: 44)
            NowPlayingScrubber()
                .padding(.horizontal, 2)
                .padding(.top, 16)
            MinimalTransportControls(
                backdrop: colors,
                showQueue: $showQueueOnMobile,
                onOpenDestination: onOpenDestination
            )
                .padding(.horizontal, 2)
        }
        .accessibilityIdentifier("immersiveControls")
    }

    private func toggleMinimalLyrics() {
        guard showLyricsOnMobile || player.lyrics?.isEmpty == false else { return }
        showLyricsOnMobile.toggle()
    }

    private var minimalDismissGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                guard let dismissNowPlayingDragAction else { return }
                let translation = value.translation
                let isDownward = translation.height > 0
                    && abs(translation.height) > abs(translation.width)
                dismissNowPlayingDragAction.onChanged(isDownward ? translation.height : 0)
            }
            .onEnded { value in
                guard let dismissNowPlayingDragAction else { return }
                let translation = value.translation
                let isDownward = translation.height > 0
                    && abs(translation.height) > abs(translation.width)
                dismissNowPlayingDragAction.onEnded(
                    isDownward ? translation.height : 0,
                    isDownward ? value.predictedEndTranslation.height : 0
                )
            }
    }
    #endif

    // MARK: - Views

    private func artworkView(
        size: CGFloat,
        shadowRadius: CGFloat = 36,
        cornerRadius: CGFloat = 18
    ) -> some View {
        Group {
            if settings.openAlbumOnArtworkClick,
               let album = player.currentTrack?.album, album.id > 0, !album.name.isEmpty {
                Button {
                    onOpenDestination(.album(album.id))
                } label: {
                    artworkSurface(size: size, shadowRadius: shadowRadius, cornerRadius: cornerRadius)
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .accessibilityLabel("打开专辑：\(album.name)")
            } else {
                artworkSurface(size: size, shadowRadius: shadowRadius, cornerRadius: cornerRadius)
            }
        }
    }

    private func artworkSurface(
        size: CGFloat,
        shadowRadius: CGFloat = 36,
        cornerRadius: CGFloat = 18
    ) -> some View {
        ZStack {
            Rectangle()
                .fill(.white.opacity(0.06))
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                )
            if let artworkImage {
                Image(platformImage: artworkImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
                    .overlay {
                        AnimatedArtwork(isActive: true, cornerRadius: cornerRadius)
                            .allowsHitTesting(false)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: shadowRadius, y: shadowRadius * 0.5)
        .animation(.easeIn(duration: 0.25), value: artworkImage != nil)
        .scaleEffect(player.isPlaying ? 1 : 0.95)
        .animation(AppAnimation.bouncy, value: player.isPlaying)
    }

    private var trackMetaView: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Text(player.currentTrack?.name ?? "")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if player.currentTrack?.fee == 1 {
                    VIPBadge()
                }
            }
            if let track = player.currentTrack {
                NowPlayingTrackDestinationLinks(
                    track: track,
                    font: .system(size: 13.5),
                    color: .white.opacity(0.65),
                    onOpenDestination: onOpenDestination
                )
            }
        }
        .frame(maxWidth: 400)
    }

    private func leftColumn(artworkSize: CGFloat) -> some View {
        VStack(spacing: 26) {
            Spacer()

            if settings.nowPlayingMode == .vinyl {
                VinylTurntableView(
                    artworkImage: artworkImage,
                    isPlaying: player.isPlaying,
                    trackId: player.currentTrack?.id,
                    size: artworkSize,
                    onTap: {
                        player.togglePlayPause()
                    },
                    onNextTrack: {
                        player.next()
                    },
                    onPreviousTrack: {
                        player.previous()
                    }
                )
            } else {
                artworkView(size: artworkSize)
            }
            trackMetaView

            VStack(spacing: 14) {
                NowPlayingScrubber()
                    .frame(maxWidth: 380)
                controls(showsSoundEffects: true)
            }

            Spacer()
        }
        .padding(.trailing, hasLyricsColumn ? 30 : 0)
    }

    private func controls(showsSoundEffects: Bool = false) -> some View {
        // Equal-width slots so the row always fits the screen: fixed-size
        // buttons in a plain HStack summed wider than a phone (≈430pt with the
        // like button), overflowing the layout and shoving the overlays and
        // metadata off the right edge. `maxWidth: .infinity` per control makes
        // the row scale to any width instead.
        HStack(spacing: 0) {
            // The like slot stays even when the track is briefly unavailable:
            // adding or removing it re-divides the equal-width row, which made
            // every other control jump sideways during a track change.
            Group {
                if let track = player.currentTrack {
                    let liked = account.isLiked(track.id)
                    circleButton(
                        icon: liked ? "heart.fill" : "heart",
                        size: 15, tint: liked ? Theme.accent : nil
                    ) {
                        Task { await account.toggleLike(trackID: track.id) }
                    }
                    .accessibilityLabel(liked ? "取消喜欢" : "喜欢")
                } else {
                    Color.clear.frame(width: 40, height: 40)
                }
            }
            .frame(maxWidth: .infinity)

            if player.isFMMode {
                circleButton(icon: "trash", size: 14) {
                    player.fmTrash()
                }
                .accessibilityLabel("不喜欢")
                .frame(maxWidth: .infinity)
            } else {
                // All three queue orders on the one button; the cycle skips
                // AutoMix wherever it could do nothing (AutoMix off, order
                // off), so this row keeps its present width and its two-state
                // behaviour there — as it does on iOS, which has no AutoMix at
                // all. Only the three values below differ per platform.
                circleButton(
                    icon: queueOrderIcon, size: 14,
                    tint: queueOrderIsActive ? Theme.accent : nil,
                    action: cycleQueueOrder
                )
                #if os(macOS)
                .accessibilityLabel(player.queueOrder.controlHelp)
                #else
                .accessibilityLabel("随机播放")
                .accessibilityAddTraits(player.shuffleEnabled ? .isSelected : [])
                #endif
                .frame(maxWidth: .infinity)
                circleButton(icon: "backward.fill", size: 16) {
                    player.previous()
                }
                .accessibilityLabel("上一首")
                .frame(maxWidth: .infinity)
            }

            playPauseButton()
                .frame(maxWidth: .infinity)

            circleButton(icon: "forward.fill", size: 16) {
                player.next()
            }
            .accessibilityLabel("下一首")
            .frame(maxWidth: .infinity)

            RoutePickerButton(diameter: 40, glyphSize: 15)
                .frame(maxWidth: .infinity)

            #if os(iOS)
            if showsSoundEffects {
                SoundEffectsButton(
                    action: { showSoundEffects = true },
                    diameter: 40,
                    glyphSize: 15
                )
                .frame(maxWidth: .infinity)
            }
            #endif

            if player.isFMMode {
                Image(systemName: "wave.3.right.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: 40, height: 40)
                    .frame(maxWidth: .infinity)
            } else {
                circleButton(
                    icon: player.repeatMode == .one ? "repeat.1" : "repeat",
                    size: 14,
                    tint: player.repeatMode != .off ? Theme.accent : nil
                ) {
                    player.cycleRepeatMode()
                }
                .accessibilityLabel("循环播放")
                .accessibilityValue(repeatModeAccessibilityValue)
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityIdentifier("nowPlayingTransport")
    }

    private func playPauseButton(diameter: CGFloat = 58, glyphSize: CGFloat = 21) -> some View {
        Button {
            player.togglePlayPause()
        } label: {
            ZStack {
                Circle()
                    .fill(.white)
                    .frame(width: diameter, height: diameter)
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: glyphSize, weight: .bold))
                    .foregroundStyle(.black.opacity(0.85))
                    .contentTransition(.opacity)
            }
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
    }

    // MARK: - Queue-order control

    /// The queue-order button's three platform-dependent values. macOS cycles
    /// `listed → shuffled → autoMix`; iOS has no AutoMix and toggles shuffle.

    private var queueOrderIcon: String {
        #if os(macOS)
        player.queueOrder.symbolName
        #else
        "shuffle"
        #endif
    }

    /// Spoken state of the repeat button, which cycles three modes.
    private var repeatModeAccessibilityValue: Text {
        switch player.repeatMode {
        case .off: return Text("不循环")
        case .all: return Text("列表循环")
        case .one: return Text("单曲循环")
        }
    }

    private var queueOrderIsActive: Bool {
        #if os(macOS)
        player.queueOrder != .listed
        #else
        player.shuffleEnabled
        #endif
    }

    private func cycleQueueOrder() {
        #if os(macOS)
        player.cycleQueueOrder()
        #else
        player.toggleShuffle()
        #endif
    }

    private func circleButton(icon: String, size: CGFloat,
                              tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(tint ?? .white.opacity(0.8))
                .frame(width: 40, height: 40)
                .background(.white.opacity(0.1), in: Circle())
        }
        .buttonStyle(.pressable)
    }

    // MARK: - Lyrics column

    @ViewBuilder
    private var regularLyricsColumn: some View {
        #if os(iOS)
        IOSImmersiveLyricsColumn(horizontal: true)
        #else
        lyricsColumn
        #endif
    }

    private var lyricsColumn: some View {
        lyricsScroll(topInset: 200, bottomInset: 240, horizontalPadding: 24)
            .overlay(alignment: .topTrailing) {
                LyricSourceBadge()
                    .padding(.top, 6)
                    .padding(.trailing, 8)
            }
    }

    // MARK: - Regular right column

    /// The song's comments sit beside its lyrics, one switch away, so a song
    /// without lyrics still has a right column when it has comments.
    private var hasRegularRightColumn: Bool {
        hasLyricsColumn || commentsTrack != nil
    }

    private var commentsTrack: Track? {
        guard let track = player.currentTrack,
              SongCommentsMenuButton.isAvailable(for: track) else { return nil }
        return track
    }

    private var regularRightColumn: some View {
        ZStack(alignment: .top) {
            Group {
                if regularColumnPage == .comments, let track = commentsTrack {
                    RegularCommentsPanel(track: track)
                        .id(track.id)
                        .padding(.top, 52)
                        .transition(.opacity)
                } else if hasLyricsColumn {
                    // 和「沉浸歌词」横屏、以及竖屏播放页用同一块 MelismaKit
                    // 面板：同样的字号曲线、同样的弹簧滚动和逐字扫光。
                    // 以前这里自绘列表，横过来像换了个播放器。
                    // 那块面板只有 iOS 有，macOS 继续走原来的自绘列表。
                    regularLyricsColumn
                        .transition(.opacity)
                } else {
                    Text("暂无歌词")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if commentsTrack != nil {
                RegularColumnSwitch(selection: $regularColumnPage)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: regularColumnPage)
    }

    /// The scrolling lyric list shared by the regular page and the
    /// landscape immersive page. Insets are the space parked above and below
    /// the lines so the active one can sit mid-viewport; the short landscape
    /// page needs them much smaller than a full-height window does.
    @ViewBuilder
    private func lyricsScroll(
        topInset: CGFloat,
        bottomInset: CGFloat,
        horizontalPadding: CGFloat,
        karaoke: Bool = false
    ) -> some View {
        if let lyrics = player.lyrics, !lyrics.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: karaoke ? .center : .leading,
                               spacing: karaoke ? 20 : 26) {
                        Color.clear.frame(height: topInset)
                        ForEach(lyrics.lines) { line in
                            Group {
                                if karaoke {
                                    landscapeKaraokeLine(line, isActive: line.id == activeIndex)
                                } else {
                                    bigLyricLine(line, isActive: line.id == activeIndex)
                                }
                            }
                            .id(line.id)
                        }
                        Color.clear.frame(height: bottomInset)
                    }
                    .padding(.horizontal, horizontalPadding)
                }
                // Inside the per-track identity so a mid-flick track change
                // tears the tracking down with the list and clears the flag.
                .lyricsScrollTracking(isUserScrolling: $isUserScrolling)
                // A new track gets a fresh list: reusing the old scroll view
                // crossfaded the outgoing and incoming lines on top of each
                // other for one frame while `lyrics` reloaded.
                .id(player.currentTrack?.id)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.12),
                            .init(color: .black, location: 0.85),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .onChange(of: lyricsCursor.activeIndex) { index in
                    guard index != activeIndex else { return }
                    activeIndex = index
                    guard !isUserScrolling, let index else { return }
                    withAnimation(.spring(response: 0.8, dampingFraction: 0.85)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
                .onAppear {
                    // The cursor only fires on a line change, which can be many
                    // seconds away — on re-entering the page, adopt where the
                    // song already is instead of waiting for the next line.
                    adoptCursor(proxy: proxy)
                }
                .onChange(of: player.currentTrack?.id) { _ in
                    activeIndex = nil
                    isUserScrolling = false
                }
            }
        } else if player.lyrics?.isInstrumental == true {
            VStack(spacing: 10) {
                Image(systemName: "music.quarternote.3")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.white.opacity(0.4))
                Text("纯音乐，请欣赏")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bigLyricLine(_ line: LyricLine, isActive: Bool) -> some View {
        Button {
            player.seek(to: line.time)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                if settings.lyricsAnnotation == .romaji, let romaji = line.romaji {
                    Text(romaji)
                        .font(.system(size: isActive ? 15 : 13, weight: .medium))
                        .foregroundStyle(.white.opacity(isActive ? 0.52 : 0.28))
                }
                LyricMainText(
                    line: line, isActive: isActive,
                    size: isActive ? 26 : 20, weight: isActive ? .bold : .semibold,
                    verbatim: settings.verbatimLyrics
                )
                if settings.showLyricsTranslation, let translation = line.translation {
                    Text(translation)
                        .font(.system(size: isActive ? 16 : 14, weight: .medium))
                        .foregroundStyle(.white.opacity(isActive ? 0.52 : 0.28))
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .blur(radius: isActive || isUserScrolling ? 0 : 0.6)
            .scaleEffect(isActive ? 1.02 : 1, anchor: .leading)
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: isActive)
        .animation(.easeOut(duration: 0.25), value: isUserScrolling)
    }

    /// Centre-aligned karaoke line for the landscape page. The active line is
    /// large and carries the verbatim wipe like a KTV subtitle; the neighbours
    /// stay smaller and dimmer so the eye follows the sung line.
    private func landscapeKaraokeLine(_ line: LyricLine, isActive: Bool) -> some View {
        Button {
            player.seek(to: line.time)
        } label: {
            VStack(spacing: 7) {
                if settings.lyricsAnnotation == .romaji, let romaji = line.romaji {
                    Text(romaji)
                        .font(.system(size: isActive ? 16 : 13, weight: .medium))
                        .foregroundStyle(.white.opacity(isActive ? 0.7 : 0.3))
                }
                LyricMainText(
                    line: line, isActive: isActive,
                    size: isActive ? 32 : 21,
                    weight: isActive ? .bold : .medium,
                    verbatim: settings.verbatimLyrics,
                    alignment: .center
                )
                if settings.showLyricsTranslation, let translation = line.translation {
                    Text(translation)
                        .font(.system(size: isActive ? 17 : 14, weight: .medium))
                        .foregroundStyle(.white.opacity(isActive ? 0.52 : 0.28))
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .opacity(isActive ? 1 : 0.6)
            .scaleEffect(isActive ? 1 : 0.97)
            .blur(radius: isActive || isUserScrolling ? 0 : 0.4)
            .shadow(color: .black.opacity(isActive ? 0.45 : 0),
                    radius: isActive ? 18 : 0, y: isActive ? 6 : 0)
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: isActive)
        .animation(.easeOut(duration: 0.25), value: isUserScrolling)
    }
}


/// The main lyric line. Renders karaoke-style per-character highlighting from
/// verbatim (`yrc`) timings, driven live by the player, when the line is active
/// and verbatim data exists; otherwise a plain line.
///
/// Whether the line carries furigana is `LyricText`'s decision; the wipe is
/// handed down as per-character opacity so it reads the same either way.
struct LyricMainText: View {
    let line: LyricLine
    let isActive: Bool
    let size: CGFloat
    let weight: Font.Weight
    let verbatim: Bool
    var inactiveOpacity: Double = 0.45
    var alignment: NSTextAlignment = .left

    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var windowVisibility = MainWindowVisibility.shared

    var body: some View {
        if isActive, verbatim, let words = line.words, !words.isEmpty {
            #if os(macOS)
            // The wipe runs on a display link inside the host: a per-frame
            // SwiftUI value here re-measured the page's whole layout while a
            // verbatim line was up (see KaraokeLyricLine).
            KaraokeLyricLine(
                line: line,
                words: words,
                size: size,
                weight: weight,
                alignment: alignment,
                playing: player.isPlaying && windowVisibility.isVisible
            )
            #else
            TimelineView(.animation(
                minimumInterval: 1 / 30,
                paused: !player.isPlaying || !windowVisibility.isVisible
            )) { _ in
                LyricText(
                    line: line, size: size, weight: weight, color: .white,
                    alignment: alignment,
                    alphas: Self.alphas(for: line, words: words, at: player.livePlaybackTime)
                )
            }
            #endif
        } else {
            LyricText(
                line: line, size: size, weight: weight,
                color: .white.opacity(isActive ? 1 : inactiveOpacity),
                alignment: alignment
            )
        }
    }

    /// One opacity per character of `line.text`: sung characters are bright,
    /// the current one fades in, unsung stay dim. A word's time is shared by
    /// its letters; punctuation and spaces take none and light up with the
    /// character before them (or the first one, when they open the line).
    static func alphas(for line: LyricLine, words: [LyricWord], at time: TimeInterval) -> [Double] {
        let unsung = 0.28
        var out: [Double] = []
        for word in words {
            let chars = Array(word.text)
            guard !chars.isEmpty else { continue }
            let letters = chars.indices.filter { chars[$0].isLetter || chars[$0].isNumber }
            let slots = letters.isEmpty ? Array(chars.indices) : letters
            // A token the service timed at nothing still ramps, over 50 ms.
            let per = max(word.duration, 0.05) / Double(slots.count)
            var lit: [Int: Double] = [:]
            for (slot, index) in slots.enumerated() {
                let frac = min(max((time - (word.start + per * Double(slot))) / per, 0), 1)
                lit[index] = unsung + (1 - unsung) * frac
            }
            let opening = lit[slots[0]] ?? unsung
            for index in chars.indices {
                out.append(lit[index] ?? out.last ?? opening)
            }
        }
        // The words' text joined is the line's text; should they ever differ,
        // keep one opacity per character of the line.
        let joined = words.map(\.text).joined()
        guard joined.count != line.text.count else { return out }
        let leading = joined.count - joined.drop(while: \.isWhitespace).count
        return Array(out.dropFirst(leading).prefix(line.text.count))
    }
}

#if os(iOS)
private struct IOSImmersiveLyricsColumn: View {
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var settings: SettingsManager
    // MelismaKit 的原生逐字歌词：解析、排版、弹簧滚动、模糊与扫光都由它负责，
    // 这里只把 kumone 已解析好的歌词映射过去（见 MelismaLyricsSurface.swift）。
    @StateObject private var melisma: MelismaLyricsModel
    /// 旧版歌词组件（设置里「歌词组件」切到旧版时用）。
    @StateObject private var legacy: MelismaLegacyModel
    private let horizontal: Bool
    var chromeHidden: Bool = false
    /// 这一列歌词是否在前台（切到封面/评论页时为 false）。
    var active: Bool = true
    /// 底部浮层（控制栏）占掉的高度。大于 0 时按实际视口高度换算
    /// 底部渐隐区，控制栏浮在上面也不会压住正在唱的那几行。
    var bottomInset: CGFloat = 0
    var onUserScroll: ((CGFloat) -> Void)? = nil
    var onLyricTap: (() -> Void)? = nil

    init(horizontal: Bool = false,
         chromeHidden: Bool = false,
         active: Bool = true,
         bottomInset: CGFloat = 0,
         onUserScroll: ((CGFloat) -> Void)? = nil,
         onLyricTap: (() -> Void)? = nil) {
        self.chromeHidden = chromeHidden
        self.active = active
        self.bottomInset = bottomInset
        self.onUserScroll = onUserScroll
        self.onLyricTap = onLyricTap
        self.horizontal = horizontal
        // LyricsView 是 UIKit 视图，必须在主线程构造；SwiftUI 的 View init
        // 本身没有隔离标注，这里显式声明。
        _melisma = StateObject(wrappedValue: MainActor.assumeIsolated {
            MelismaLyricsModel(horizontal: horizontal)
        })
        _legacy = StateObject(wrappedValue: MainActor.assumeIsolated {
            MelismaLegacyModel(horizontal: horizontal)
        })
    }

    var body: some View {
        Group {
            if bottomInset > 0 {
                GeometryReader { proxy in
                    column(viewportHeight: proxy.size.height)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            } else {
                column(viewportHeight: nil)
            }
        }
    }

    /// 控制栏可见时，歌词底部在控制栏上沿之前就淡到全透明；
    /// 收起后渐隐区下移，多出的几句保持全亮，只在最底边淡出。
    private func bottomFade(for viewportHeight: CGFloat?) -> (opaque: CGFloat, end: CGFloat) {
        guard !chromeHidden else { return (0.96, 0.985) }
        guard bottomInset > 0, let height = viewportHeight, height > 1 else {
            return (0.86, 0.97)
        }
        let clear = min(1, max(0.45, (height - bottomInset) / height))
        return (clear * 0.84, clear)
    }

    /// 无歌词 / 加载中占位固定在视口 30% 高度，和真正唱的那一行同一个
    /// 锚点，不居中浮在屏幕中间。
    private func emptyStateOffset(_ viewportHeight: CGFloat?) -> CGFloat {
        guard let height = viewportHeight, height > 1 else { return 0 }
        return height * 0.30 - height / 2
    }

    private func column(viewportHeight: CGFloat?) -> some View {
        let fade = bottomFade(for: viewportHeight)
        return ZStack {
            // 渲染器必须常驻：切歌时 `lyrics` 先变 nil、等解析完再变新歌词。
            // 以前按 `if let lyrics` 装卸这个视图，新歌词到达那一刻视图才
            // 插入，`onAppear` 的 install 跑在布局完成之前，歌词装进去却
            // 看不见——退出播放页重进、布局就绪后才显示出来。
            //
            // 组件版本由设置里的「歌词组件」决定：新版 Metal / 旧版 CoreAnimation。
            // 两个模型都常驻（各自 @StateObject），切换只是换挂哪个视图，
            // 切回来时歌词立刻在，不用重新解析。
            Group {
                if settings.lyricsEngine == .legacy {
                    MelismaLegacySurface(
                        model: legacy,
                        chromeHidden: chromeHidden,
                        bottomOpaque: fade.opaque,
                        bottomFadeEnd: fade.end,
                        onUserScroll: onUserScroll, onLyricTap: onLyricTap,
                        active: active)
                        // 旧版歌词组件横向铺满屏幕，32pt 边距由歌词内边距承担，
                        // 否则内容区左右边界会把行首字母裁一半。
                        .padding(.horizontal, -32)
                } else {
                    MelismaLyricsSurface(
                        model: melisma,
                        chromeHidden: chromeHidden,
                        bottomOpaque: fade.opaque,
                        bottomFadeEnd: fade.end,
                        onUserScroll: onUserScroll, onLyricTap: onLyricTap,
                        active: active)
                }
            }
                .accessibilityIdentifier("syncedLyricsScroll")
                .overlay(alignment: .topTrailing) {
                    LyricSourceBadge()
                        .padding(.top, 4)
                        .padding(.trailing, 6)
                }
                // 不要把可见性绑在 `hasLyrics` 上。词是异步匹配出来的，切歌
                // 瞬间为 nil；这一层的 body 在分页容器里不一定跟着刷新，
                // 透明度会永久停在 0——渲染器据此判定「祖先不可见」，停掉
                // 帧循环、手势也不响应，表现就是整首空白、滑不动，直到页面
                // 被重建。没有词时下面的空态会盖在上面，歌词层保持可见即可。
                .allowsHitTesting(hasLyrics)
                // 和 MeloX 一样整层走 plusLighter：歌词是「发光」叠在
                // 背景上，逐字扫过时亮度和背景的流动光影互相叠加，才有
                // 那种比纯白更亮、又带着背景色的融合感。
                // 流体背景是 Metal 图层，SwiftUI 的 plusLighter 采样不到
                // 它；那里的混色靠半透明流体露出底层封面渐变，所以这层
                // 用 normal，避免叠色结果不可控。
                // 旧版歌词组件（Metal 旧版本 / CoreAnimation 渲染）没法进
                // MelismaStage 单画布，这里至少让它对流体背景也走 plusLighter，
                // 能吃到多少背景色就混多少；新版引擎仍由 stage 在片元着色器
                // 里和实时流体像素混色。
                .blendMode(
                    settings.playerBackgroundStyle == .fluidArtwork
                        && settings.lyricsEngine != .legacy
                        ? .normal : .plusLighter
                )

            if !hasLyrics {
                if player.lyrics?.isInstrumental == true {
                    VStack(spacing: 10) {
                        Image(systemName: "music.quarternote.3")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.white.opacity(0.4))
                        Text("纯音乐，请欣赏")
                            .font(.system(size: 15))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(y: emptyStateOffset(viewportHeight))
                } else if player.lyricsPhase == .empty {
                    VStack(spacing: 14) {
                        Image(systemName: "text.quote")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(.white.opacity(0.35))
                        Text("暂无歌词")
                            .font(.system(size: 15))
                            .foregroundStyle(.white.opacity(0.6))
                        Button {
                            player.retryLyrics()
                        } label: {
                            Text("重试")
                                .font(.system(size: 14, weight: .semibold))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .background(.white.opacity(0.12), in: Capsule())
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(y: emptyStateOffset(viewportHeight))
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .offset(y: emptyStateOffset(viewportHeight))
                }
            }
        }
        // 新歌词到达时补一次装载：切歌时这一列可能正被转场跳过，
        // 订阅链漏掉也能靠这里补上。内部会按内容判重，重复调用无副作用。
        .onReceive(player.$lyrics) { lyrics in
            melisma.reload(lyrics, duration: player.duration)
        }
        // TTML 是同一首歌的二次装载，可能发生在页面已经稳定显示之后。
        // 不加 force：内层已经装过时 reload 会按内容判重直接返回，
        // 只有内层被 TabView 跳过时才在这里补装，不会连续装两遍。
        .onReceive(player.$lyricTTML) { ttml in
            melisma.reload(player.lyrics, ttml: ttml, duration: player.duration)
        }
    }

    private var hasLyrics: Bool {
        // TTML 也可能先于平台歌词单独到达（Apple 卡密直接返回 TTML 时
        // 基准解析结果可能是空的）。只看 lyrics 会让渲染层整体 opacity 0，
        // 表现就是「角标已经在，屏幕整首空白」。
        player.lyrics?.isEmpty == false
            || player.lyricTTML?.document.groups.isEmpty == false
    }
}

// MARK: - Compact now-playing sections

private enum ImmersiveArtworkTransition {
    /// A time-based ease-out curve stays fluid at the display's native refresh rate.
    static let animation = Animation.timingCurve(
        0.16,
        1,
        0.3,
        1,
        duration: 0.42
    )
    /// 进入歌词页后左上角那张封面。84pt 在真机上偏大、压住了标题行，
    /// 收到 68pt；比最初的 62pt 略大，视觉上仍然是一张图而不是头像。
    static let compactArtworkDimension: CGFloat = 68
    static let compactHeaderSpacing: CGFloat = 14
    static let expandedMetadataOffset = -(
        compactArtworkDimension + compactHeaderSpacing
    )
}

/// 控制栏三层各自的收起位移与错峰延迟，数值取自 MeloX（进度条 180 /
/// 播放键 165 / 功能键 148）。越靠上的层滑得越远，收起时像依次沉下去。
private enum ImmersiveChromeLayer {
    case progress
    case transport
    case secondary

    var hiddenOffset: CGFloat {
        switch self {
        case .progress: 180
        case .transport: 165
        case .secondary: 148
        }
    }

    var showDelay: Double {
        switch self {
        case .progress: 0.025
        case .transport: 0.05
        case .secondary: 0.075
        }
    }

    var hideDelay: Double {
        switch self {
        case .progress: 0.075
        case .transport: 0.05
        case .secondary: 0.025
        }
    }
}

private enum ImmersiveArtworkFrame: Hashable {
    case compact
    case expanded
}

private struct ImmersiveArtworkFramePreferenceKey: PreferenceKey {
    static var defaultValue: [ImmersiveArtworkFrame: Anchor<CGRect>] = [:]

    static func reduce(
        value: inout [ImmersiveArtworkFrame: Anchor<CGRect>],
        nextValue: () -> [ImmersiveArtworkFrame: Anchor<CGRect>]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct CompactTrackHeader: View {
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @State private var showAddToPlaylist = false
    @State private var commentsTrack: Track?
    @State private var showPlaybackInfo = false

    let showsExpandedArtwork: Bool
    let onOpenDestination: (Destination) -> Void
    /// Tap handler for the compact cover (used to collapse lyrics back to
    /// artwork). The real image floats above this placeholder with hit-testing
    /// disabled, so taps land here.
    var onTapArtwork: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: ImmersiveArtworkTransition.compactHeaderSpacing) {
            Color.clear
                .frame(
                    width: ImmersiveArtworkTransition.compactArtworkDimension,
                    height: ImmersiveArtworkTransition.compactArtworkDimension
                )
                .anchorPreference(
                    key: ImmersiveArtworkFramePreferenceKey.self,
                    value: .bounds
                ) { [.compact: $0] }
                .contentShape(Rectangle())
                .onTapGesture { onTapArtwork?() }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(player.currentTrack?.name ?? "")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if player.currentTrack?.fee == 1 {
                        VIPBadge()
                    }
                }
                if let track = player.currentTrack {
                    NowPlayingTrackDestinationLinks(
                        track: track,
                        font: .subheadline,
                        color: .white.opacity(0.62),
                        onOpenDestination: onOpenDestination
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(
                x: showsExpandedArtwork
                    ? ImmersiveArtworkTransition.expandedMetadataOffset
                    : 0
            )
            // 让位是纯位移，先把标题/歌手整块合成到一张层上：动画期间只搬
            // 纹理，不再每帧重新测量、重绘两行文字（歌名长的尤其明显）。
            .compositingGroup()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("immersiveTrackMetadata")

            if let track = player.currentTrack {
                let liked = account.isLiked(track.id)
                HStack(spacing: 0) {
                    Button {
                        Task { await account.toggleLike(trackID: track.id) }
                    } label: {
                        Image(systemName: liked ? "heart.fill" : "heart")
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(liked ? Theme.accent : .white.opacity(0.88))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel(liked ? "取消收藏" : "收藏")
                    .accessibilityIdentifier("immersiveFavoriteButton")

                    Menu {
                        TrackDownloadActions(track: track, showsIcons: true)
                        TrackBlacklistMenu(track: track, showsIcons: true)
                        SongCommentsMenuButton(track: track, showsIcons: true) {
                            commentsTrack = track
                        }
                        Divider()
                        Button {
                            player.addToPlayNext(track)
                        } label: {
                            Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
                        }

                        Button {
                            showAddToPlaylist = true
                        } label: {
                            Label("加入歌单…", systemImage: "music.note.list")
                        }

                        if track.album.id > 0, !track.album.name.isEmpty {
                            Button {
                                onOpenDestination(.album(track.album.id))
                            } label: {
                                Label("前往专辑", systemImage: "square.stack")
                            }
                        }

                        Divider()

                        #if os(iOS)
                        SleepTimerMenu(player: player)
                        #endif

                        Divider()

                        Button {
                            showPlaybackInfo = true
                        } label: {
                            Label("播放信息", systemImage: "waveform.badge.magnifyingglass")
                        }

                        Button {
                            Platform.copyToPasteboard(
                                string: Upstream.songPageURL(id: track.id)?.absoluteString ?? ""
                            )
                            ToastCenter.shared.show(String(localized: "链接已复制"))
                        } label: {
                            Label("复制链接", systemImage: "link")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("更多操作")
                    .accessibilityIdentifier("immersiveMoreMenu")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .sheet(isPresented: $showAddToPlaylist) {
            if let track = player.currentTrack {
                AddToPlaylistSheet(track: track)
            }
        }
        .sheet(isPresented: $showPlaybackInfo) {
            PlaybackInfoView()
        }
        .sheet(item: $commentsTrack) { track in
            SongCommentsView(track: track, scheme: .dark)
        }
    }
}

private struct CompactTransportControls: View {
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        Group {
            if player.isFMMode {
                // 私人 FM 的「上一首」是垃圾桶，上游控件只画箭头，退回旧实现。
                legacyBody
            } else {
                GeometryReader { proxy in
                    // 比旧的四个等宽空隙再往外放一点点，切歌键不会被
                    // 放大的箭头视觉上贴住暂停；3.5 是折中值。
                    let spacing = max(0, (proxy.size.width - 72 * 3) / 3.5)
                    TransportControls(
                        isPlaying: player.isPlaying,
                        configuration: ControlConfiguration(
                            metrics: ControlMetrics(
                                hitSize: 72,
                                // 上游箭头的字形只占舞台的一半左右，暂停
                                // 占九成，两者不能直接填同一个数。切歌再
                                // 大一档：58 调到 64，视觉约 32pt，仍比
                                // 暂停的 34pt 小一点。
                                playSymbolSize: 38,
                                skipSymbolSize: 64,
                                spacing: spacing
                            ),
                            style: ControlStyle(
                                tintColor: .srgb(red: 1, green: 1, blue: 1),
                                hapticFeedback: .none
                            ),
                            accessibilityLabels: ControlAccessibilityLabels(
                                play: "播放",
                                pause: "暂停",
                                previous: "上一首",
                                next: "下一首"
                            )
                        ),
                        onPrevious: { player.previous() },
                        onPlayPause: { player.togglePlayPause() },
                        onNext: { player.next() }
                    )
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .center
                    )
                }
            }
        }
        .frame(height: 84)
    }

    private var legacyBody: some View {
        HStack {
            Spacer()
            Button(action: player.isFMMode ? player.fmTrash : player.previous) {
                Image(systemName: player.isFMMode ? "trash" : "backward.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .frame(width: 72, height: 72)
                    // 只让图标附近可以点：整框都是热区的话，离按钮很远
                    // 的误触也会触发切歌（Yingxia #4064 同款修法）。
                    .contentShape(Rectangle().inset(by: 14))
            }
            .accessibilityLabel(player.isFMMode ? "不喜欢" : "上一首")
            Spacer()
            Button(action: player.togglePlayPause) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .frame(width: 72, height: 72)
                    .contentShape(Rectangle().inset(by: 14))
                    // 对齐 Yingxia：SF Symbol 替换动画。以前手写 ZStack
                    // 双图标叠透明度，是为了绕开旧 contentTransition 的
                    // 重影；symbolEffect(.replace) 是专门的替换动画，
                    // 不会出现两套字形同帧叠加。
                    .contentTransition(.symbolEffect(.replace))
                    .animation(.smooth(duration: 0.12), value: player.isPlaying)
            }
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            Spacer()
            Button(action: player.next) {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .frame(width: 72, height: 72)
                    .contentShape(Rectangle().inset(by: 14))
            }
            .accessibilityLabel("下一首")
            Spacer()
        }
        .frame(height: 84)
        .foregroundStyle(.white)
        // 只变暗、不缩放：缩放中的白色图标会拖出一层半透明的外轮廓。
        .buttonStyle(ImmersiveTransportButtonStyle())
    }
}

private struct ImmersiveTransportButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}

#if os(iOS)
private struct CompactVolumePopover: View {
    @EnvironmentObject private var player: PlayerService
    @State private var isDragging = false

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 16, weight: .medium))

            GeometryReader { geo in
                let height = geo.size.height
                let fraction = min(max(CGFloat(player.volume), 0), 1)
                ZStack(alignment: .bottom) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white.opacity(0.82))
                        .frame(height: height * fraction)
                }
                .frame(width: isDragging ? 12 : 8)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            isDragging = true
                            updateVolume(at: value.location.y, height: height)
                        }
                        .onEnded { value in
                            updateVolume(at: value.location.y, height: height)
                            isDragging = false
                        }
                )
                .animation(.spring(response: 0.24, dampingFraction: 0.82), value: isDragging)
            }
            .frame(width: 32, height: 132)
            .accessibilityElement()
            .accessibilityLabel("音量")
            .accessibilityValue("\(Int((player.volume * 100).rounded()))%")
            .accessibilityAdjustableAction(adjustVolume)

            Image(systemName: player.volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                .font(.system(size: 14, weight: .medium))
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(alignment: .bottom) {
            Triangle()
                .fill(.white.opacity(0.18))
                .frame(width: 16, height: 8)
                .offset(y: 8)
        }
    }

    private func updateVolume(at location: CGFloat, height: CGFloat) {
        guard height > 0 else { return }
        player.volume = Float(min(max(1 - location / height, 0), 1))
    }

    private func adjustVolume(_ direction: AccessibilityAdjustmentDirection) {
        let step: Float = 0.05
        switch direction {
        case .increment:
            player.volume = min(player.volume + step, 1)
        case .decrement:
            player.volume = max(player.volume - step, 0)
        @unknown default:
            break
        }
    }
}

private struct CompactVolumeButtonAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private struct CompactSecondaryControls: View {
    @EnvironmentObject private var player: PlayerService
    @Binding var showsVolumeControl: Bool
    let showsLyrics: Bool
    let showsQueue: Bool
    let canOpenComments: Bool
    let onToggleLyrics: () -> Void
    let onToggleQueue: () -> Void
    let onOpenComments: () -> Void
    let onOpenSoundEffects: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            secondaryButton(
                icon: showsLyrics && !showsQueue ? "quote.bubble.fill" : "quote.bubble",
                label: showsLyrics ? "显示封面" : "显示歌词",
                isActive: showsLyrics && !showsQueue
            ) { onToggleLyrics() }

            RoutePickerButton(diameter: 44, glyphSize: 17)
                .frame(maxWidth: .infinity)

            SoundEffectsButton(
                action: onOpenSoundEffects,
                diameter: 44,
                glyphSize: 17
            )
            .frame(maxWidth: .infinity)

            // 音量入口不再占底部这一格，换成评论区（音量面板与按钮
            // 代码保留在 `volumeButton` 里，需要时换回来即可）。
            secondaryButton(
                icon: "text.bubble",
                label: "查看评论"
            ) { onOpenComments() }
            .disabled(!canOpenComments)
            .opacity(canOpenComments ? 1 : 0.35)

            secondaryButton(
                icon: "list.bullet",
                label: showsQueue ? "关闭播放队列" : "显示播放队列",
                isActive: showsQueue
            ) { onToggleQueue() }
        }
    }

    /// 原来的音量入口，暂时不上屏。
    private var volumeButton: some View {
        secondaryButton(
            icon: volumeIcon,
            label: showsVolumeControl ? "关闭音量控制" : "显示音量控制",
            isActive: showsVolumeControl
        ) {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                showsVolumeControl.toggle()
            }
        }
        // The panel itself is drawn by the page (`volumeLayer`), above
        // everything else, from this button's frame.
        .anchorPreference(key: CompactVolumeButtonAnchorKey.self, value: .bounds) { $0 }
    }

    private var volumeIcon: String {
        let volume = player.volume
        if volume == 0 { return "speaker.slash" }
        if volume < 0.5 { return "speaker.wave.1" }
        return "speaker.wave.2"
    }

    private func secondaryButton(
        icon: String,
        label: LocalizedStringKey,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(isActive ? Theme.accent : .white.opacity(0.72))
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.08), in: Circle())
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.closeSubpath()
        }
    }
}
#endif

private struct CompactQueueContent: View {
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                modeButton(
                    icon: "arrow.right",
                    label: "顺序播放",
                    isActive: !player.shuffleEnabled && player.repeatMode == .off,
                    action: enableSequentialPlayback
                )
                modeButton(
                    icon: "shuffle",
                    label: player.shuffleEnabled ? "关闭随机播放" : "随机播放",
                    isActive: player.shuffleEnabled,
                    action: player.toggleShuffle
                )
                modeButton(
                    icon: "repeat",
                    label: "列表循环",
                    isActive: player.repeatMode == .all
                ) {
                    player.repeatMode = player.repeatMode == .all ? .off : .all
                }
                modeButton(
                    icon: "repeat.1",
                    label: "单曲循环",
                    isActive: player.repeatMode == .one
                ) {
                    player.repeatMode = player.repeatMode == .one ? .off : .one
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text("继续播放")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Text("\(player.upcomingTracks.count) 首")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.46))
                    // 系统编辑模式下把手区域约 44pt 宽、三横杠图形居中，
                    // 图形右缘距行右缘约 13pt，计数按这个值缩进才真对齐。
                    .padding(.trailing, 13)
            }

            if player.upcomingTracks.isEmpty {
                VStack(spacing: 8) {
                    PlaybackHandoffList()
                    Image(systemName: "list.bullet")
                        .font(.system(size: 28, weight: .light))
                    Text("播放队列是空的")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                queueList
            }
        }
        .padding(.top, 6)
    }

    /// 队列交给系统 `List` 的 `onMove`：长按一行抬起来、上下拖就换位，
    /// 让位动画和抬起的浮层都是系统行为，不再自己拼一套拖放手势。
    private var queueList: some View {
        List {
            PlaybackHandoffList()
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            ForEach(queueEntries) { entry in
                CompactQueueRow(track: entry.track, upcomingIndex: entry.index)
                    // 插播行（playNextList）钉在正在播放的那首后面，不参与排序。
                    .moveDisabled(entry.index < player.playNextList.count)
                    .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            .onMove { source, destination in
                player.moveUpcomingTracks(fromOffsets: source, toOffset: destination)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        #if os(iOS)
        // 不用点「编辑」：常驻可重排状态，长按行就能拖。
        .environment(\.editMode, .constant(.active))
        #endif
        .mask(
            // 只在最后几十点收掉：默认三色停靠点会把整个下半屏都
            // 淡进去，最后一首看起来像被切掉一大块。
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.84),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    /// 队列里同一首歌可能出现两次，用「歌曲 + 第几次出现」做行身份，
    /// 系统拖动时才能稳定跟踪每一行。
    private var queueEntries: [CompactQueueEntry] {
        var occurrences: [Int: Int] = [:]
        return Array(player.upcomingTracks.prefix(100)).enumerated().map { index, track in
            let seen = occurrences[track.id, default: 0]
            occurrences[track.id] = seen + 1
            return CompactQueueEntry(id: "\(track.id)-\(seen)", track: track, index: index)
        }
    }

    private func modeButton(
        icon: String,
        label: LocalizedStringKey,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(isActive ? Color.black.opacity(0.76) : .white.opacity(0.76))
                .frame(maxWidth: .infinity, minHeight: 42)
                .background(
                    isActive ? AnyShapeStyle(.white.opacity(0.66)) : AnyShapeStyle(.white.opacity(0.1)),
                    in: Capsule()
                )
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func enableSequentialPlayback() {
        if player.shuffleEnabled {
            player.toggleShuffle()
        }
        player.repeatMode = .off
    }
}

/// 队列里的一行。`id` 用「歌曲 + 第几次出现」，既稳定又允许同一首歌重复。
private struct CompactQueueEntry: Identifiable {
    let id: String
    let track: Track
    let index: Int
}

private struct CompactQueueRow: View {
    let track: Track
    let upcomingIndex: Int

    @EnvironmentObject private var player: PlayerService

    var body: some View {
        Button {
            player.jumpToUpcoming(at: upcomingIndex, matching: track.id)
        } label: {
            HStack(spacing: 11) {
                CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(120), animated: false)
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                    Text(track.artistNames)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                // 这里不再放时长：列表常驻可重排状态，行尾那段位置
                // 留给系统 List 的拖动把手，两个挤在一起会很难看。
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(track.name)，\(track.artistNames)")
    }
}



private struct IOSMinimalLyricsColumn: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var clock = PlayerService.shared.clock
    @EnvironmentObject private var settings: SettingsManager

    let onClose: () -> Void

    @State private var activeIndex: Int?
    @State private var selectedIndex: Int?
    @State private var nearestIndex: Int?
    @State private var lineCenters: [Int: CGFloat] = [:]
    @State private var isDragging = false
    @State private var suppressesAutoScroll = false
    @State private var scrollSettleTask: Task<Void, Never>?
    @State private var selectionTimeoutTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let lyrics = player.lyrics, !lyrics.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                Color.clear.frame(height: geometry.size.height / 2)
                                ForEach(lyrics.lines) { line in
                                    lyricLine(
                                        line,
                                        isActive: line.id == activeIndex,
                                        isSelected: line.id == selectedIndex,
                                        availableWidth: geometry.size.width
                                    ) {
                                        guard let selectedIndex else {
                                            closeLyrics()
                                            return
                                        }
                                        guard selectedIndex == line.id else {
                                            returnToActiveLine(proxy: proxy)
                                            return
                                        }
                                        selectionTimeoutTask?.cancel()
                                        selectionTimeoutTask = nil
                                        suppressesAutoScroll = true
                                        player.seek(to: line.time) {
                                            suppressesAutoScroll = false
                                        }
                                        activeIndex = line.id
                                        self.selectedIndex = nil
                                        nearestIndex = nil
                                    }
                                    .id(line.id)
                                    .background {
                                        GeometryReader { lineGeometry in
                                            Color.clear.preference(
                                                key: MinimalLyricCentersKey.self,
                                                value: [
                                                    line.id: lineGeometry.frame(
                                                        in: .named("immersiveLyrics")
                                                    ).midY
                                                ]
                                            )
                                        }
                                    }
                                }
                                Color.clear.frame(height: geometry.size.height / 2)
                            }
                            .padding(.horizontal, 2)
                        }
                        .coordinateSpace(name: "immersiveLyrics")
                        .mask(edgeMask)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: closeLyrics)
                        .accessibilityIdentifier("syncedLyricsScroll")
                        .onPreferenceChange(MinimalLyricCentersKey.self) { centers in
                            lineCenters = centers
                            guard isDragging || scrollSettleTask != nil else { return }
                            nearestIndex = nearestLine(
                                to: geometry.size.height / 2,
                                in: centers
                            )
                            guard !isDragging else { return }
                            scheduleScrollSelection(
                                guideY: geometry.size.height / 2,
                                proxy: proxy
                            )
                        }
                        .onAppear {
                            activeIndex = lyrics.activeIndex(at: clock.progress + 0.2)
                            if let activeIndex {
                                Task { @MainActor in
                                    await Task.yield()
                                    proxy.scrollTo(activeIndex, anchor: .center)
                                }
                            }
                        }
                        .onChange(of: clock.progress) { _ in
                            let index = lyrics.activeIndex(at: clock.progress + 0.2)
                            guard index != activeIndex else { return }
                            activeIndex = index
                            guard !suppressesAutoScroll,
                                  !isDragging, scrollSettleTask == nil,
                                  selectedIndex == nil, let index else { return }
                            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.38)) {
                                proxy.scrollTo(index, anchor: .center)
                            }
                        }
                        .onChange(of: player.currentTrack?.id) { _ in
                            activeIndex = nil
                            selectedIndex = nil
                            nearestIndex = nil
                            suppressesAutoScroll = false
                            scrollSettleTask?.cancel()
                            scrollSettleTask = nil
                            selectionTimeoutTask?.cancel()
                            selectionTimeoutTask = nil
                        }
                        .simultaneousGesture(
                            DragGesture()
                                .onChanged { _ in
                                    if !isDragging {
                                        scrollSettleTask?.cancel()
                                        scrollSettleTask = nil
                                        selectionTimeoutTask?.cancel()
                                        selectionTimeoutTask = nil
                                        selectedIndex = nil
                                        isDragging = true
                                    }
                                    nearestIndex = nearestLine(
                                        to: geometry.size.height / 2,
                                        in: lineCenters
                                    )
                                }
                                .onEnded { _ in
                                    isDragging = false
                                    scheduleScrollSelection(
                                        guideY: geometry.size.height / 2,
                                        proxy: proxy
                                    )
                                }
                        )
                        .overlay {
                            selectionGuide(lyrics: lyrics)
                        }
                    }
                } else if player.lyrics?.isInstrumental == true {
                    VStack(spacing: 10) {
                        Image(systemName: "music.quarternote.3")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.white.opacity(0.4))
                        Text("纯音乐，请欣赏")
                            .font(.system(size: 15))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: closeLyrics)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onDisappear {
            scrollSettleTask?.cancel()
            selectionTimeoutTask?.cancel()
        }
    }

    @ViewBuilder
    private func selectionGuide(lyrics: ParsedLyrics) -> some View {
        let isScrolling = isDragging || scrollSettleTask != nil
        if let index = isScrolling ? nearestIndex : selectedIndex,
           lyrics.lines.indices.contains(index) {
            HStack(spacing: 8) {
                if isScrolling {
                    Canvas { context, size in
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: size.height / 2))
                        path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                        context.stroke(
                            path,
                            with: .color(.white.opacity(0.45)),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                        )
                    }
                    .frame(height: 1)
                } else {
                    Spacer()
                }

                Text(Formatters.duration(lyrics.lines[index].time))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.72))
                    .offset(x: 25)
            }
            .padding(.horizontal, 2)
            .allowsHitTesting(false)
        }
    }

    private func nearestLine(to guideY: CGFloat, in centers: [Int: CGFloat]) -> Int? {
        centers.min { abs($0.value - guideY) < abs($1.value - guideY) }?.key
    }

    private func scheduleScrollSelection(guideY: CGFloat, proxy: ScrollViewProxy) {
        scrollSettleTask?.cancel()
        // ponytail: iOS 16 has no scroll phase API; replace with onScrollPhaseChange
        // when the deployment target reaches iOS 18.
        scrollSettleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let selection = nearestLine(to: guideY, in: lineCenters) ?? nearestIndex
            selectedIndex = selection
            nearestIndex = selection
            scrollSettleTask = nil
            guard let selection else { return }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                proxy.scrollTo(selection, anchor: .center)
            }
            scheduleSelectionTimeout(proxy: proxy)
        }
    }

    private func scheduleSelectionTimeout(proxy: ScrollViewProxy) {
        selectionTimeoutTask?.cancel()
        selectionTimeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, selectedIndex != nil else { return }
            returnToActiveLine(proxy: proxy)
        }
    }

    private func returnToActiveLine(proxy: ScrollViewProxy) {
        selectionTimeoutTask?.cancel()
        selectionTimeoutTask = nil
        selectedIndex = nil
        nearestIndex = nil
        guard let activeIndex else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            proxy.scrollTo(activeIndex, anchor: .center)
        }
    }

    private func closeLyrics() {
        scrollSettleTask?.cancel()
        scrollSettleTask = nil
        selectionTimeoutTask?.cancel()
        selectionTimeoutTask = nil
        selectedIndex = nil
        nearestIndex = nil
        isDragging = false
        onClose()
    }

    private var edgeMask: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.12),
                .init(color: .black, location: 0.85),
                .init(color: .clear, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func lyricLine(
        _ line: LyricLine,
        isActive: Bool,
        isSelected: Bool,
        availableWidth: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                if settings.lyricsAnnotation == .romaji, let romaji = line.romaji {
                    Text(romaji)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(isActive ? 0.52 : 0.28))
                        .fixedSize(horizontal: false, vertical: true)
                        .scaleEffect(isActive ? 1.02 : 12.0 / 13.0, anchor: .leading)
                }

                LyricMainText(
                    line: line, isActive: isActive,
                    size: 17, weight: .bold,
                    verbatim: settings.verbatimLyrics
                )
                    .fixedSize(horizontal: false, vertical: true)
                    .scaleEffect(isActive ? 1.02 : 16.0 / 17.0, anchor: .leading)

                if settings.showLyricsTranslation, let translation = line.translation {
                    Text(translation)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(isActive ? 0.52 : 0.28))
                        .fixedSize(horizontal: false, vertical: true)
                        .scaleEffect(isActive ? 1.02 : 12.0 / 13.0, anchor: .leading)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.white.opacity(isSelected ? 0.14 : 0))
            )
            .contentShape(Rectangle())
            .padding(.trailing, availableWidth * (1 - 1 / 1.02))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.spring(response: 0.28, dampingFraction: 0.9), value: isActive)
        .animation(.easeOut(duration: 0.18), value: isSelected)
    }
}

private struct MinimalLyricCentersKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]

    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

// MARK: - Minimal track info row

private struct MinimalTrackInfoRow: View {
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @State private var showAddToPlaylist = false
    @State private var commentsTrack: Track?
    @State private var airPlayRequest = 0
    @State private var showPlaybackInfo = false
    let onOpenDestination: (Destination) -> Void
    let onOpenSoundEffects: () -> Void
    var metadataOnly = false
    var actionsOnly = false

    var body: some View {
        Group {
            if metadataOnly {
                metadata(alignment: .center, textAlignment: .center)
                    .padding(.horizontal, 48)
            } else if actionsOnly {
                if let track = player.currentTrack {
                    HStack {
                        favoriteButton(for: track)
                        Spacer()
                        SoundEffectsButton(
                            action: onOpenSoundEffects,
                            diameter: 44,
                            glyphSize: 18,
                            showsBackground: false
                        )
                        moreMenu(for: track)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    metadata(alignment: .leading, textAlignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let track = player.currentTrack {
                        favoriteButton(for: track)
                        SoundEffectsButton(
                            action: onOpenSoundEffects,
                            diameter: 44,
                            glyphSize: 18,
                            showsBackground: false
                        )
                        moreMenu(for: track)
                    }
                }
            }
        }
        .sheet(isPresented: $showPlaybackInfo) {
            PlaybackInfoView()
        }
        .sheet(isPresented: $showAddToPlaylist) {
            if let track = player.currentTrack {
                AddToPlaylistSheet(track: track)
            }
        }
        .sheet(item: $commentsTrack) { track in
            SongCommentsView(track: track, scheme: .dark)
        }
    }

    private func metadata(
        alignment: HorizontalAlignment,
        textAlignment: TextAlignment
    ) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            HStack(spacing: 6) {
                Text(player.currentTrack?.name ?? "")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if player.currentTrack?.fee == 1 {
                    VIPBadge()
                }
            }
            if let track = player.currentTrack {
                NowPlayingTrackDestinationLinks(
                    track: track,
                    font: .footnote,
                    color: .white.opacity(0.62),
                    onOpenDestination: onOpenDestination
                )
            }
        }
        .multilineTextAlignment(textAlignment)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("immersiveTrackMetadata")
    }

    private func favoriteButton(for track: Track) -> some View {
        let liked = account.isLiked(track.id)
        return Button {
            Task { await account.toggleLike(trackID: track.id) }
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(liked ? Theme.accent : .white.opacity(0.88))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(liked ? "取消收藏" : "收藏")
        .accessibilityIdentifier("immersiveFavoriteButton")
    }

    private func moreMenu(for track: Track) -> some View {
        Menu {
            TrackDownloadActions(track: track, showsIcons: true)
            TrackBlacklistMenu(track: track, showsIcons: true)
            SongCommentsMenuButton(track: track, showsIcons: true) {
                commentsTrack = track
            }
            Divider()
            Button {
                airPlayRequest += 1
            } label: {
                Label("AirPlay", systemImage: "airplayaudio")
            }

            Button {
                player.addToPlayNext(track)
            } label: {
                Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
            }

            Button {
                showAddToPlaylist = true
            } label: {
                Label("加入歌单…", systemImage: "music.note.list")
            }

            if track.album.id > 0, !track.album.name.isEmpty {
                Button {
                    onOpenDestination(.album(track.album.id))
                } label: {
                    Label("前往专辑", systemImage: "square.stack")
                }
            }

            Divider()

            #if os(iOS)
            SleepTimerMenu(player: player)

            Divider()
            #endif

            Button {
                showPlaybackInfo = true
            } label: {
                Label("播放信息", systemImage: "waveform.badge.magnifyingglass")
            }

            Button {
                Platform.copyToPasteboard(
                    string: Upstream.songPageURL(id: track.id)?.absoluteString ?? ""
                )
                ToastCenter.shared.show(String(localized: "链接已复制"))
            } label: {
                Label("复制链接", systemImage: "link")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("更多操作")
        .accessibilityIdentifier("immersiveMoreMenu")
        .background {
            RoutePickerButton(
                diameter: 1, glyphSize: 1, request: airPlayRequest,
                tint: .clear, background: .clear
            )
            .opacity(0.01)
        }
    }
}

private struct MinimalTransportControls: View {
    @EnvironmentObject private var player: PlayerService
    let backdrop: ArtworkColors
    @Binding var showQueue: Bool
    let onOpenDestination: (Destination) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button {
                showQueue = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .accessibilityLabel("播放列表")
            .accessibilityIdentifier("immersivePlaylistButton")
                .frame(maxWidth: .infinity)

            Button(action: player.isFMMode ? player.fmTrash : player.previous) {
                Image(systemName: player.isFMMode ? "trash" : "backward.fill")
                    .font(.system(size: 25, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 58)
            }
            .accessibilityLabel(player.isFMMode ? "不喜欢" : "上一首")

            Button(action: player.togglePlayPause) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 38, weight: .bold))
                    .contentTransition(.opacity)
                    .frame(maxWidth: .infinity, minHeight: 64)
            }
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

            Button(action: player.next) {
                Image(systemName: "forward.fill")
                    .font(.system(size: 25, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 58)
            }
            .accessibilityLabel("下一首")

            playbackModeButton
                .frame(maxWidth: .infinity)
        }
        .foregroundStyle(.white)
        .buttonStyle(.pressable)
        .sheet(isPresented: $showQueue) {
            queueSheet
                .modifier(OfflinePlaybackAlert(player: player, onDownloads: {
                    showQueue = false
                    onOpenDestination(.downloaded)
                }, enabled: showQueue && player.showNowPlaying))
                .modifier(MeteredDownloadAlert(enabled: showQueue && player.showNowPlaying))
        }
    }

    @ViewBuilder
    private var queueSheet: some View {
        if #available(iOS 16.4, *) {
            IOSPlaybackQueueView(backdrop: backdrop)
                .presentationDetents([.fraction(0.5)])
                .presentationBackgroundInteraction(.enabled)
        } else {
            IOSPlaybackQueueView(backdrop: backdrop)
                .presentationDetents([.fraction(0.5)])
        }
    }

    @ViewBuilder
    private var playbackModeButton: some View {
        if player.isFMMode {
            Color.clear
                .frame(height: 44)
        } else {
            Button(action: player.cyclePlaybackMode) {
                Image(systemName: playbackModeIcon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(playbackModeTint)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playbackModeLabel)
        }
    }

    private var playbackModeIcon: String {
        if player.shuffleEnabled { return "shuffle" }
        switch player.repeatMode {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private var playbackModeTint: Color {
        (player.shuffleEnabled || player.repeatMode != .off)
            ? Theme.accent
            : .white.opacity(0.88)
    }

    private var playbackModeLabel: LocalizedStringKey {
        if player.shuffleEnabled { return "随机播放" }
        switch player.repeatMode {
        case .off: return "顺序播放"
        case .all: return "列表循环"
        case .one: return "单曲循环"
        }
    }
}


#endif


// MARK: - Scrubber (white-on-dark variant)

struct NowPlayingScrubber: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var clock = PlayerService.shared.clock

    /// 拖动中的位置（比例 0…1）。松手前不写回播放器，避免每次移动都触发 seek。
    @State private var dragging: Double?
    /// 一次拖动的起点：当时的比例和手指的 x。拖动按位移算；点击（位移
    /// 小于 6pt）才直接跳到落点。
    @State private var origin: (fraction: Double, x: CGFloat)?
    /// seek 的目标位置。松手后进度条停在这里，等播放器报告的位置追上来
    /// 再交还显示权——AVPlayer 在 seek 落定前的采样不可信，直接照它显示，
    /// 进度条会先跳满（采样把条目时长当成当前时间）再弹回原处。
    @State private var seekingTo: Double?

    private var total: Double { max(player.duration, 0) }
    private var position: Double {
        if let dragging { return dragging * total }
        if let seekingTo { return seekingTo }
        // 时长未知（total = 0）时保留原始进度，别把时间显示成 0:00。
        return total > 0 ? min(clock.progress, total) : clock.progress
    }
    private var fraction: Double {
        guard total > 0 else { return 0 }
        return min(max(position / total, 0), 1)
    }
    private var canSeek: Bool { total > 0 }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                let barHeight: CGFloat = dragging == nil ? 7 : 12
                ZStack(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.22))
                        // 填充是「矩形再裁成胶囊」，不是单独一条胶囊：进度很小时，
                        // 一条比高度还窄的胶囊会画成两头尖的透镜，左端圆角也丢了。
                        Rectangle()
                            .fill(.white.opacity(
                                player.autoMixTransitioning ? 1 : (dragging == nil ? 0.78 : 1)))
                            .frame(width: max(0, width * fraction))
                    }
                    .frame(width: width, height: barHeight)
                    .clipShape(Capsule())
                    // 混音呼吸发光：splayer-next `SSlider` 的 `.s-slider--glow`
                    // 是给已播放段套两层 drop-shadow 并做 1.4 秒呼吸。SwiftUI
                    // 里对应 `.shadow`，光晕必须画在裁切层之外才不会被裁掉。
                    if player.autoMixTransitioning {
                        ScrubberGlow(
                            width: max(0, width * fraction),
                            height: barHeight)
                    }
                }
                .frame(width: width, height: barHeight)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        // 原样对齐 Yingxia 的 MusicScrubber：拖动从「按下的
                        // 比例 + 手指位移」算（视频播放器的做法），点击才跳。
                        .onChanged { value in
                            guard canSeek, width > 0 else { return }
                            if dragging == nil { player.isScrubbing = true }
                            let start = origin ?? (fraction, value.startLocation.x)
                            origin = start
                            dragging = min(1, max(0, start.fraction + Double((value.location.x - start.x) / width)))
                        }
                        .onEnded { value in
                            defer {
                                dragging = nil
                                origin = nil
                                player.isScrubbing = false
                            }
                            guard canSeek, width > 0 else { return }
                            let tapped = hypot(value.translation.width, value.translation.height) < 6
                            let target = tapped
                                ? min(1, max(0, Double(value.startLocation.x / width)))
                                : dragging
                            if let target {
                                seekingTo = target * total
                                player.seek(to: target * total)
                            }
                        }
                )
                // 松手后 7pt、拖动时 12pt，只动画粗细，不改变占位高度。
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 22)
            .opacity(canSeek ? 1 : 0.5)
            .allowsHitTesting(canSeek)
            // 拖到一半歌曲被换掉（自动下一首、外设控制）时手势的 onEnded
            // 不一定会来；isScrubbing 卡在 true 会停掉进度采样，30 秒加载
            // 超时就会无限切歌。切歌即复位。
            .onChange(of: player.currentTrack?.id) { _ in
                if dragging != nil {
                    dragging = nil
                    origin = nil
                    player.isScrubbing = false
                }
            }
            .onChange(of: clock.progress) { newValue in
                // 播放器报告的位置追上目标了：交还显示权。落在窗口外的
                // 采样（seek 前的旧位置、或把时长当当前时间的脏值）不认。
                if let seekingTo, abs(newValue - seekingTo) < 0.8 {
                    self.seekingTo = nil
                }
            }

            HStack {
                Text(Formatters.duration(position))
                Spacer()
                Text(canSeek ? "-" + Formatters.duration(max(0, total - position)) : "--:--")
            }
            .font(.system(size: 11.5).monospacedDigit())
            .foregroundStyle(.white.opacity(0.55))
        }
    }
}


/// 混音时已播放段的呼吸发光，严格对齐 splayer-next `SSlider` 的
/// `.s-slider--glow` + `s-slider-breathe`：只叠两层 drop-shadow
/// （3px / 8px）在 1.4 秒里呼吸到 4px / 12px。
///
/// 不要加第三层大半径光晕：半径一大，胶囊上下两条直边就会被糊成
/// 一条上下切边明显的光带；也不要 .plusLighter，splayer 的
/// drop-shadow 是正常混合，加成混合会在封面偏亮时过曝成一整块。
private struct ScrubberGlow: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        TimelineView(.animation) { context in
            let period: Double = 1.4
            let phase = context.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: period) / period
            // 0 → 1 → 0，对应 CSS 的 alternate 呼吸。
            let breathe = 0.5 - 0.5 * cos(phase * 2 * .pi)
            Capsule()
                .fill(.white)
                .frame(width: max(0, width), height: height)
                .shadow(color: .white.opacity(0.80 + 0.15 * breathe),
                        radius: 3 + breathe)
                .shadow(color: .white.opacity(0.35 + 0.15 * breathe),
                        radius: 8 + 4 * breathe)
                // 大半径光晕：正常混合、不裁切，所以只会在上下形成柔和的
                // 渐隐，不会再出现之前那种上下被切平的直边。
                .shadow(color: .white.opacity(0.16 + 0.10 * breathe),
                        radius: 14 + 6 * breathe)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Mini lyrics (compact now-playing)

/// Three synced lyric lines (previous / current / next) filling the gap
/// between the track meta and the transport controls on compact layouts.
/// Tapping opens the full lyrics page.
struct MiniLyricsView: View {
    let onOpen: () -> Void

    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var lyricsCursor = PlayerService.shared.lyricsCursor

    private var lines: (previous: LyricLine?, current: LyricLine?, next: LyricLine?) {
        guard let lyrics = player.lyrics, !lyrics.isEmpty else { return (nil, nil, nil) }
        guard let index = lyricsCursor.activeIndex else {
            return (nil, nil, lyrics.lines.first)
        }
        let all = lyrics.lines
        return (
            index > 0 ? all[index - 1] : nil,
            all[index],
            index + 1 < all.count ? all[index + 1] : nil
        )
    }

    var body: some View {
        let (previous, current, next) = lines
        Group {
            if current != nil || next != nil {
                VStack(spacing: 12) {
                    line(previous, emphasized: false)
                    line(current, emphasized: true)
                    line(next, emphasized: false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: current?.id)
            } else {
                Color.clear
            }
        }
    }

    @ViewBuilder
    private func line(_ line: LyricLine?, emphasized: Bool) -> some View {
        if emphasized, let line, let words = line.words, !words.isEmpty {
            // 大封面下的当前行跟沉浸页用同一套逐字逻辑：KaraokeLyricLine
            // 自己挂 display link 读播放时间，高亮和声音是对齐的，也不会
            // 因为外层 SwiftUI 刷新把整行重排。
            KaraokeLyricLine(
                line: line,
                words: words,
                size: 17,
                weight: .bold,
                alignment: .center,
                playing: player.isAudiblyPlaying
            )
            .frame(maxWidth: .infinity)
            .id(line.id)
        } else {
            Text(line?.text.isEmpty == false ? line!.text : " ")
                .font(.system(size: emphasized ? 17 : 14, weight: emphasized ? .bold : .medium))
                .foregroundStyle(.white.opacity(emphasized ? 1 : 0.45))
                .lineLimit(1)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
                .id(line?.id)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}

