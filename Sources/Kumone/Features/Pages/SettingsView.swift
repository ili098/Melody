import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @State private var audioCacheUsage: String = String(localized: "计算中…")
    @State private var imageCacheUsage: String = String(localized: "计算中…")
    @State private var cacheError: String?
    @State private var showLayoutAdjustment = false
    @State private var showAMLLLyricAdjustment = false
    @State private var showAppleMusicAMLLLyricAdjustment = false

    var body: some View {
        Form {
            Section("播放") {
                Toggle("简洁模式", isOn: $settings.compactSettingsMode)
                if !settings.compactSettingsMode {
                    Text("开启后隐藏所有设置项的说明文字，页面更紧凑")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Picker("音质", selection: $settings.audioQuality) {
                    ForEach(AudioQuality.allCases) { quality in
                        Text(quality.displayName).tag(quality)
                    }
                }
                Toggle("预加载下一首", isOn: $settings.preloadNextTrack)
                if !settings.compactSettingsMode {
                    Text("播放5秒后自动预加载下一首歌，切换时秒开不卡顿")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("启动时自动播放上次歌曲", isOn: $settings.autoResumeLastPlayback)
                if !settings.compactSettingsMode {
                    Text("打开软件后自动恢复上次未播放完的歌曲")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("断开蓝牙设备自动暂停", isOn: $settings.autoPauseOnRouteChange)
                if !settings.compactSettingsMode {
                    Text("断开蓝牙耳机或拔出耳机时自动暂停播放")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("播放暂停淡出淡入", isOn: $settings.fadeEnabled)
                if !settings.compactSettingsMode {
                    Text("播放和暂停时音量平滑过渡，避免突然变化")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("播放失败自动切换平台", isOn: $settings.enableSourcePlatformFallback)
                if !settings.compactSettingsMode {
                    Text("当前音源播放失败时自动尝试其他平台音源")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("FLAC 精准同步", isOn: $settings.preciseFLAC)
                if !settings.compactSettingsMode {
                    Text("播放无损 FLAC 时后台下载到本机并转成无损 PCM，拖动进度条和歌词同步更精准")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if settings.preciseFLAC {
                    Toggle("精准同步存储", isOn: $settings.preciseSyncStorageEnabled)
                    if !settings.compactSettingsMode {
                        Text("开启后切歌不删除下载文件，下次播放直接命中本地缓存，播放更快；超出存储限额自动清理最久未播放的歌曲")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if settings.preciseSyncStorageEnabled {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("最大存储量")
                                Spacer()
                                Text("\(settings.preciseSyncStorageMaxGB) GB")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(
                                value: Binding(
                                    get: { Double(settings.preciseSyncStorageMaxGB) },
                                    set: { settings.preciseSyncStorageMaxGB = Int($0) }
                                ),
                                in: 1...10,
                                step: 1
                            )
                        }
                        if !settings.compactSettingsMode {
                            Text("缓存文件超出此容量时，自动删除最久未播放的歌曲")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                NavigationLink {
                    EqualizerView()
                } label: {
                    Text("均衡器")
                }
                NavigationLink {
                    LXSourceManageView()
                } label: {
                    Text("自定义音源")
                }
                NavigationLink {
                    LXSourceStatusView()
                } label: {
                    Text("音源状态")
                }
                if !settings.compactSettingsMode {
                    Text("激活自定义音源后，所有歌曲（包括网易云歌曲）均通过自定义音源解析播放，不再走网易云官方通道，网易云 VIP 将不生效。无损音质取决于音源脚本实际返回的质量。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("账号") {
                if let profile = account.profile {
                    LabeledContent("网易云账号", value: profile.nickname)
                    Button("退出网易云登录", role: .destructive) {
                        Task { await AccountStore.shared.logout() }
                    }
                } else {
                    Text("网易云未登录")
                        .foregroundStyle(.secondary)
                }
            }

            Section("导入外部歌单") {
                NavigationLink {
                    PlaylistImportView()
                } label: {
                    Text("歌单导入")
                }
            }

            Section("外观") {
                Picker("主题", selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                #if os(iOS)
                Picker("底部栏样式", selection: $settings.tabBarStyle) {
                    ForEach(TabBarStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                if settings.tabBarStyle == .liquidGlass {
                    NavigationLink {
                        LiquidGlassSettingsView()
                    } label: {
                        Label("第三方液态玻璃调节", systemImage: "slider.horizontal.3")
                    }
                    Text("iOS 26 及以上系统建议保持默认底部栏样式即可。第三方液态玻璃基于 Metal 自定义渲染，可能造成较明显的性能损失和滑动卡顿，低配设备尤其明显。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                #endif
                #if os(macOS)
                // macOS only renders two now-playing layouts — 黑胶 and the
                // regular page; the iOS 沉浸/简洁 options all fall back to the
                // regular page here, so offering four was misleading (#105).
                // Map any non-vinyl value onto Apple Music so a stored default (e.g.
                // 沉浸模式) still shows a valid selection.
                Picker("播放页模式", selection: Binding(
                    get: { settings.nowPlayingMode == .vinyl ? .vinyl : .appleMusic },
                    set: { settings.nowPlayingMode = $0 }
                )) {
                    Text(NowPlayingMode.vinyl.displayName).tag(NowPlayingMode.vinyl)
                    Text(NowPlayingMode.appleMusic.displayName).tag(NowPlayingMode.appleMusic)
                }
                #else
                Picker("播放页模式", selection: Binding(
                    get: {
                        NowPlayingMode.selectableCases.contains(settings.nowPlayingMode)
                            ? settings.nowPlayingMode
                            : NowPlayingMode.fallback
                    },
                    set: { settings.nowPlayingMode = $0 }
                )) {
                    ForEach(NowPlayingMode.selectableCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                #endif
                Toggle("显示歌词翻译", isOn: $settings.showLyricsTranslation)
                Toggle("显示 VIP 歌曲标识", isOn: $settings.showVIPBadge)
                Toggle("逐字歌词（卡拉OK）", isOn: $settings.verbatimLyrics)
                Toggle("动态封面", isOn: $settings.dynamicCoverEnabled)
                if !settings.compactSettingsMode {
                    Text("仅 Apple Music 和沉浸模式 V2 生效，需登录网易云账号")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("锁屏动态封面", isOn: $settings.lockScreenDynamicCover)
                if !settings.compactSettingsMode {
                    Text("iOS 18+ 锁屏显示动态封面（歌曲有动态封面时生效）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("锁屏沉浸封面", isOn: $settings.lockScreenImmersiveArtwork)
                if !settings.compactSettingsMode {
                    Text("iOS 26+ 锁屏全屏沉浸封面，支持动态封面循环播放")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("强制 120Hz 高刷新率", isOn: $settings.forceHighRefresh)
                if !settings.compactSettingsMode {
                    Text("强制界面以 80-120Hz 高刷新率运行，滑动更流畅（可能增加耗电）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("Apple Music 使用 AMLL", isOn: $settings.appleMusicUseAMLL)
                if !settings.compactSettingsMode {
                    Text("开启后 Apple Music 模式使用 AMLL 流动背景和逐字扫光歌词，关闭则恢复原版")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if settings.nowPlayingMode == .appleMusic {
                    Picker("Apple Music 背景模式", selection: $settings.appleMusicBackgroundMode) {
                        ForEach(SettingsManager.AppleMusicBackgroundMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    if !settings.compactSettingsMode {
                        Text("设置 Apple Music 播放器的背景为暗色或浅色")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // MARK: Apple Music AMLL歌词调整（独立设置，和沉浸模式v2分开）
                    if settings.appleMusicUseAMLL {
                        Divider()
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showAppleMusicAMLLLyricAdjustment.toggle()
                            }
                        } label: {
                            HStack {
                                Text("AMLL歌词调整")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: showAppleMusicAMLLLyricAdjustment ? "chevron.up" : "chevron.down")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        if showAppleMusicAMLLLyricAdjustment {
                            // 歌词顶部位置
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("歌词顶部位置")
                                    Spacer()
                                    Text("\(settings.appleMusicAmllLyricTop)px")
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: Binding(
                                    get: { Double(settings.appleMusicAmllLyricTop) },
                                    set: { settings.appleMusicAmllLyricTop = Int($0) }
                                ), in: 50...400, step: 5)
                            }
                            .padding(.top, 4)

                            // 歌词底部位置
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("歌词底部位置")
                                    Spacer()
                                    Text("\(settings.appleMusicAmllLyricBottom)px")
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: Binding(
                                    get: { Double(settings.appleMusicAmllLyricBottom) },
                                    set: { settings.appleMusicAmllLyricBottom = Int($0) }
                                ), in: 100...500, step: 5)
                            }

                            // 歌词左右位置
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("歌词左右位置")
                                    Spacer()
                                    Text(settings.appleMusicAmllLyricHorizontal > 0 ? "+\(settings.appleMusicAmllLyricHorizontal)" : "\(settings.appleMusicAmllLyricHorizontal)")
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: Binding(
                                    get: { Double(settings.appleMusicAmllLyricHorizontal) },
                                    set: { settings.appleMusicAmllLyricHorizontal = Int($0) }
                                ), in: -200...200, step: 5)
                            }

                            // 歌词字号
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("歌词字号")
                                    Spacer()
                                    Text("\(settings.appleMusicAmllFontSize)pt")
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: Binding(
                                    get: { Double(settings.appleMusicAmllFontSize) },
                                    set: { settings.appleMusicAmllFontSize = Int($0) }
                                ), in: 14...40, step: 1)
                            }
                            .padding(.top, 4)

                            // 歌词字重
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("歌词字重")
                                    Spacer()
                                    Text("\(settings.appleMusicAmllFontWeight)")
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: Binding(
                                    get: { Double(settings.appleMusicAmllFontWeight) },
                                    set: { settings.appleMusicAmllFontWeight = Int($0) }
                                ), in: 100...900, step: 100)
                            }

                            // 歌词字体
                            Picker("歌词字体", selection: Binding(
                                get: { settings.appleMusicAmllFontFamily },
                                set: { settings.appleMusicAmllFontFamily = $0 }
                            )) {
                                Text("系统默认").tag("")
                                Text("黑体 PingFang").tag("PingFang SC")
                                Text("SF粗体").tag("SF Pro Display")
                                if !settings.appleMusicAmllFontFamily.isEmpty,
                                   settings.appleMusicAmllFontFamily != "PingFang SC",
                                   settings.appleMusicAmllFontFamily != "SF Pro Display" {
                                    Text("自定义").tag(settings.appleMusicAmllFontFamily)
                                }
                            }
                        }
                    }
                }
                if settings.nowPlayingMode == .immersiveV2 {
                    Text("沉浸模式V2使用 AMLL 流动背景和逐字扫光歌词")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    // 播放页背景模式：流动背景 / 静态背景
                    Picker("播放页背景", selection: $settings.amllBackgroundMode) {
                        ForEach(SettingsManager.AMLLBackgroundMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    if settings.amllBackgroundMode == .flowing {
                        Text("AMLL 流动渐变背景 + 逐字扫光歌词")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("静止渐变背景 + AMLL 逐字扫光歌词")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // MARK: AMLL歌词调整
                    Divider()
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showAMLLLyricAdjustment.toggle()
                        }
                    } label: {
                        HStack {
                            Text("AMLL歌词调整")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: showAMLLLyricAdjustment ? "chevron.up" : "chevron.down")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)

                    if showAMLLLyricAdjustment {
                        // 歌词顶部位置
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("歌词顶部位置")
                                Spacer()
                                Text("\(settings.amllLyricTop)px")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.amllLyricTop) },
                                set: { settings.amllLyricTop = Int($0) }
                            ), in: 50...400, step: 5)
                        }
                        .padding(.top, 4)

                        // 歌词底部位置
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("歌词底部位置")
                                Spacer()
                                Text("\(settings.amllLyricBottom)px")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.amllLyricBottom) },
                                set: { settings.amllLyricBottom = Int($0) }
                            ), in: 100...500, step: 5)
                        }

                        // 歌词左右位置
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("歌词左右位置")
                                Spacer()
                                Text(settings.amllLyricHorizontal > 0 ? "+\(settings.amllLyricHorizontal)" : "\(settings.amllLyricHorizontal)")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.amllLyricHorizontal) },
                                set: { settings.amllLyricHorizontal = Int($0) }
                            ), in: -200...200, step: 5)
                        }

                        // 歌词字号
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("歌词字号")
                                Spacer()
                                Text("\(settings.amllFontSize)pt")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.amllFontSize) },
                                set: { settings.amllFontSize = Int($0) }
                            ), in: 14...40, step: 1)
                        }

                        // 歌词字重
                        Picker("歌词字重", selection: Binding(
                            get: { settings.amllFontWeight },
                            set: { settings.amllFontWeight = $0 }
                        )) {
                            Text("常规").tag(400)
                            Text("中等").tag(500)
                            Text("半粗").tag(600)
                            Text("粗体").tag(700)
                            Text("特粗").tag(800)
                            Text("超粗").tag(900)
                        }

                        // 歌词字体
                        Picker("歌词字体", selection: Binding(
                            get: { settings.amllFontFamily },
                            set: { settings.amllFontFamily = $0 }
                        )) {
                            Text("系统默认").tag("")
                            Text("黑体").tag("PingFang SC")
                            Text("SF粗体").tag("SF Pro Display")
                            if !settings.amllFontFamily.isEmpty,
                               settings.amllFontFamily != "PingFang SC",
                               settings.amllFontFamily != "SF Pro Display" {
                                Text("自定义").tag(settings.amllFontFamily)
                            }
                        }
                    }

                    // MARK: 沉浸模式V2参数调整
                    Divider()
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showLayoutAdjustment.toggle()
                        }
                    } label: {
                        HStack {
                            Text("沉浸模式V2参数调整")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: showLayoutAdjustment ? "chevron.up" : "chevron.down")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)

                    if showLayoutAdjustment {
                        // 大封面顶部偏移
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("大封面上下位置")
                                Spacer()
                                Text(settings.playerArtworkTopOffset > 0 ? "+\(settings.playerArtworkTopOffset)" : "\(settings.playerArtworkTopOffset)")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.playerArtworkTopOffset) },
                                set: { settings.playerArtworkTopOffset = Int($0) }
                            ), in: -300...300, step: 5)
                        }

                        // 大封面尺寸
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("大封面尺寸")
                                Spacer()
                                Text(String(format: "%.0f%%", settings.playerArtworkScale * 100))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { settings.playerArtworkScale },
                                set: { settings.playerArtworkScale = $0 }
                            ), in: 0.7...1.3, step: 0.05)
                        }

                        // 歌曲信息与封面间距
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("歌曲信息与封面间距")
                                Spacer()
                                Text("\(settings.playerTrackInfoSpacing)px")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.playerTrackInfoSpacing) },
                                set: { settings.playerTrackInfoSpacing = Int($0) }
                            ), in: 0...60, step: 2)
                        }

                        // 控制区域底部偏移
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("控制条上下位置")
                                Spacer()
                                Text(settings.playerControlsBottomOffset > 0 ? "+\(settings.playerControlsBottomOffset)" : "\(settings.playerControlsBottomOffset)")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.playerControlsBottomOffset) },
                                set: { settings.playerControlsBottomOffset = Int($0) }
                            ), in: -200...200, step: 5)
                        }

                        // 歌曲信息上下偏移
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("歌曲信息上下位置")
                                Spacer()
                                Text(settings.playerTrackInfoTopOffset > 0 ? "+\(settings.playerTrackInfoTopOffset)" : "\(settings.playerTrackInfoTopOffset)")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.playerTrackInfoTopOffset) },
                                set: { settings.playerTrackInfoTopOffset = Int($0) }
                            ), in: -300...300, step: 5)
                        }

                        // 左侧歌曲信息左右偏移
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("歌曲名/歌手左右位置")
                                Spacer()
                                Text(settings.playerTrackInfoLeftOffset > 0 ? "+\(settings.playerTrackInfoLeftOffset)" : "\(settings.playerTrackInfoLeftOffset)")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.playerTrackInfoLeftOffset) },
                                set: { settings.playerTrackInfoLeftOffset = Int($0) }
                            ), in: -200...200, step: 5)
                        }

                        // 右侧按钮左右偏移
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("爱心/更多按钮左右位置")
                                Spacer()
                                Text(settings.playerTrackInfoRightOffset > 0 ? "+\(settings.playerTrackInfoRightOffset)" : "\(settings.playerTrackInfoRightOffset)")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.playerTrackInfoRightOffset) },
                                set: { settings.playerTrackInfoRightOffset = Int($0) }
                            ), in: -200...200, step: 5)
                        }

                        // 键盘弹出时迷你播放器位置
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("键盘弹出迷你播放器位置")
                                Spacer()
                                Text(settings.keyboardMiniPlayerOffset > 0 ? "+\(settings.keyboardMiniPlayerOffset)" : "\(settings.keyboardMiniPlayerOffset)")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: Binding(
                                get: { Double(settings.keyboardMiniPlayerOffset) },
                                set: { settings.keyboardMiniPlayerOffset = Int($0) }
                            ), in: -300...300, step: 5)
                            Text("正数上移，负数下移，调到键盘上方合适位置")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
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
                NavigationLink {
                    BottomBarSettingsView()
                } label: {
                    Text("底部栏页面显示")
                }
            }

            Section("存储") {
                NavigationLink {
                    DataBackupView()
                } label: {
                    Text("数据备份")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(
                        "歌曲缓存",
                        isOn: Binding(
                            get: { settings.enableAudioCache },
                            set: { enabled in
                                settings.enableAudioCache = enabled
                                if enabled {
                                    Task { await enforceAudioCacheLimit() }
                                }
                            }
                        )
                    )
                    Text("关闭后将不读取或缓存歌曲")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if settings.enableAudioCache {
                        Slider(
                            value: Binding(
                                get: { Double(settings.audioCacheSizeMB) },
                                set: { settings.audioCacheSizeMB = Int($0.rounded()) }
                            ),
                            in: Double(SettingsManager.audioCacheSizeRangeMB.lowerBound)...Double(
                                SettingsManager.audioCacheSizeRangeMB.upperBound
                            ),
                            step: Double(SettingsManager.audioCacheSizeStepMB)
                        )
                        HStack {
                            Text("100 MB")
                            Spacer()
                            Text("1 GB")
                        }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("\(audioCacheUsage) / \(audioCacheLimit)")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("清理") {
                            Task { await clearAudioCache() }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("图片缓存")
                    HStack {
                        HStack(spacing: 4) {
                            Text("已占用")
                            Text(imageCacheUsage)
                        }
                        .foregroundStyle(.secondary)
                        Spacer()
                        Button("清理") {
                            Task { await clearImageCache() }
                        }
                    }
                }
                if let cacheError {
                    Text(cacheError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("关于") {
                LabeledContent("版本", value: appVersion)
                LabeledContent("二次修改开发者", value: "Well")

                // 使用免责声明入口（无图标，仅文字 + 右侧箭头）
                NavigationLink {
                    DisclaimerDetailView()
                } label: {
                    Text("使用免责声明")
                }

                // 开发者说明（基于 Kumone 二次修改）
                VStack(alignment: .leading, spacing: 10) {
                    Text("本软件基于 Kumone 开源项目二次修改开发，在原有基础上新增了多项功能。")
                        .font(.footnote)
                        .fontWeight(.bold)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 5) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.pink)
                        Text("鸣谢：感谢 Kumone 开源项目提供的优秀基础框架")
                            .font(.footnote)
                            .fontWeight(.bold)
                            .foregroundStyle(.primary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("调试") {
                Toggle("启用调试日志", isOn: $settings.debugLogEnabled)
                if settings.debugLogEnabled {
                    NavigationLink {
                        DebugLogView()
                    } label: {
                        HStack {
                            Text("查看调试日志")
                            Spacer()
                            Text("\(DebugLogger.shared.logs.count)条")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("记录 LX 音源请求、QRC 逐字歌词、播放状态等，用于排查问题")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .frame(width: 440, height: 600)
        #endif
        .task {
            await refreshCacheUsage()
            await enforceAudioCacheLimit()
        }
        #if os(macOS)
        .onChange(of: settings.audioCacheSizeMB) { _, _ in
            Task { await enforceAudioCacheLimit() }
        }
        #else
        .onChange(of: settings.audioCacheSizeMB) { _ in
            Task { await enforceAudioCacheLimit() }
        }
        #endif
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private var audioCacheLimit: String {
        ByteCountFormatter.string(
            fromByteCount: Int64(settings.audioCacheSizeMB) * 1_000_000,
            countStyle: .file
        )
    }

    private func refreshCacheUsage() async {
        do {
            audioCacheUsage = (try await AudioCache.shared.usage()).formatted
        } catch {
            cacheError = error.localizedDescription
        }
        do {
            imageCacheUsage = (try await ImageCache.shared.usage()).formatted
        } catch {
            cacheError = error.localizedDescription
        }
    }

    private func enforceAudioCacheLimit() async {
        guard settings.enableAudioCache else { return }
        do {
            try await AudioCache.shared.enforce(maximumSizeMB: settings.audioCacheSizeMB)
            await refreshCacheUsage()
        } catch {
            cacheError = error.localizedDescription
        }
    }

    private func clearAudioCache() async {
        do {
            try await AudioCache.shared.clear()
            ToastCenter.shared.show(String(localized: "歌曲缓存已清除"))
            await refreshCacheUsage()
        } catch {
            cacheError = error.localizedDescription
        }
    }

    private func clearImageCache() async {
        do {
            try await ImageCache.shared.clear()
            ToastCenter.shared.show(String(localized: "图片缓存已清除"))
            await refreshCacheUsage()
        } catch {
            cacheError = error.localizedDescription
        }
    }
}

// MARK: - 底部栏设置

/// 底部栏页面显示设置：可隐藏推荐/精选/漫游/搜索，"我的"强制显示不可隐藏。
struct BottomBarSettingsView: View {
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        Form {
            Section {
                Toggle("推荐", isOn: Binding(
                    get: { !settings.hideHomeTab },
                    set: { settings.hideHomeTab = !$0 }
                ))
                Toggle("精选", isOn: Binding(
                    get: { !settings.hideExploreTab },
                    set: { settings.hideExploreTab = !$0 }
                ))
                Toggle("漫游", isOn: Binding(
                    get: { !settings.hideFmTab },
                    set: { settings.hideFmTab = !$0 }
                ))
                Toggle("搜索", isOn: Binding(
                    get: { !settings.hideSearchTab },
                    set: { settings.hideSearchTab = !$0 }
                ))
            } footer: {
                Text("关闭后该页面将从底部栏隐藏。「我的」为固定入口，不可隐藏。若当前所在页面被隐藏，将自动切换到第一个可见页面。")
            }
        }
        .navigationTitle("底部栏页面显示")
        .navigationBarTitleDisplayMode(.inline)
    }
}
