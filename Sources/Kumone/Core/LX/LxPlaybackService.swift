import Foundation

/// 多音源调度：按用户排序依次尝试导入的 LX 脚本，脚本内再按音质降级。
///
/// 对应 LX-Y-Music 的「换源播放」：
/// 1. 一首歌先按偏好音质请求，失败就往下一档降（flac → 320k → 128k）；
/// 2. 当前脚本所有音质都失败，换下一个脚本；
/// 3. 全部失败才向上抛错。
@MainActor
final class LxPlaybackService {
    static let shared = LxPlaybackService()

    /// 最近一次成功的脚本，下次优先用它。
    private var lastGoodScriptID: String?
    private var lastGoodScriptName: String?
    /// 本次会话里连续超时/限流的次数。达到 2 次的脚本排到队尾，
    /// 避免每首歌都先陪它等一个完整超时。
    private var scriptPenalty: [String: Int] = [:]
    /// 已加载的脚本实例，避免每首歌都重新执行一遍脚本。
    private var engines: [String: LxEngine] = [:]
    private var loadingTasks: [String: Task<LxEngine, Error>] = [:]

    private(set) var lastError: String?
    private(set) var lastUsedScriptName: String?
    private(set) var lastUsedQuality: String?

    /// 从高到低的音质顺序。
    static let qualityRank = [
        "master", "atmos_plus", "atmos", "hires",
        "flac24bit", "flac", "320k", "192k", "128k",
    ]

    var hasEnabledScript: Bool {
        !LxScriptStore.shared.enabledScripts.isEmpty
    }

    /// 取播放直链。返回 nil 表示所有脚本都失败（`lastError` 里有原因）。
    ///
    /// - Parameter excluding: 已经试过且不能用的脚本 ID。调用方在「脚本给了
    ///   地址但播放器放不出来」时会把它加进来，再要一次，就能换到下一个脚本。
    func resolveURL(for track: Track, excluding: Set<String> = [],
                    quality requestedQuality: String? = nil,
                    silent: Bool = false,
                    validates: Bool = false) async -> LxResolvedURL? {
        let wantedQuality = requestedQuality ?? preferredQuality
        LxScriptStore.shared.load()
        let scripts = orderedScripts()
        guard !scripts.isEmpty else {
            if !silent { lastError = LxError.noSource.localizedDescription }
            return nil
        }
        // 上一次的失败文案不能带进这一次。
        if !silent { lastError = nil }

        // 地址缓存（对齐 lx-y-music 的 getStoreMusicUrl）：同一个 id + 音质
        // 解析过就先用存下的地址，省掉一次脚本往返。
        //
        // 命中必须过黑名单：黑名单里的脚本上次给的地址播放失败，若缓存
        // 还把它原样吐回来，换源就永远绕不开这条死链——「对着同一个音源
        // 反复换源、只有重启才好」就是它。lookup 会在这种命中时直接删条目。
        if let cached = MusicURLCache.lookup(
            trackID: track.id, quality: wantedQuality, excluding: excluding) {
            let hit = LxResolvedURL(
                url: cached.url,
                scriptName: lastGoodScriptName ?? String(localized: "地址缓存"),
                scriptID: cached.scriptID.isEmpty ? (lastGoodScriptID ?? "") : cached.scriptID,
                platform: "wy",
                quality: wantedQuality,
                switched: false,
                degraded: false,
                attemptCount: 0
            )
            return commit(hit, track: track, silent: silent)
        }
        // 排除集盖住全部脚本时清空：单脚本用户第一次直链播放失败就会被
        // 拉黑，不清空的话之后每次解析一次都不问脚本。
        var excluded = excluding
        if scripts.allSatisfy({ excluded.contains($0.id) }) { excluded = [] }
        let candidates = scripts.filter { !excluded.contains($0.id) }
        guard !candidates.isEmpty else {
            if !silent { lastError = String(localized: "所有音源均不可用") }
            return nil
        }

        // 顺序逐个源问，绝不并发：用户可能导入几十上百个脚本，同时初始化
        // 几十个 JSContext、同时发几十个请求，手机会直接卡死。单个源正常
        // 一两秒就返回，慢的那个排在后面也不会拖累已经成功的。
        let budget = max(90, Double(candidates.count) * 30)
        let deadline = ContinuousClock.now.advanced(by: .seconds(budget))
        var failedScripts: Set<String> = []
        var attempts = 0
        var failure: String?
        var seenURLs: Set<String> = []

        for script in candidates {
            if Task.isCancelled { return nil }
            if ContinuousClock.now >= deadline {
                failure = String(localized: "音源响应超时，请检查脚本或网络")
                break
            }

            let engine: LxEngine
            do {
                engine = try await loadEngine(for: script)
            } catch {
                // 初始化失败也要计数，否则全部超时时会报「已试 0 次」。
                attempts += 1
                failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                failedScripts.insert(script.id)
                if !silent {
                    PlaybackDiagnostics.shared.note(
                        trackID: track.id, script: script.name, quality: "-", error: failure)
                }
                continue
            }
            if Task.isCancelled { return nil }

            guard engine.supports("wy") else {
                failure = String(localized: "\(script.name) 未声明网易云音源")
                continue
            }

            let attempt = await tryQualities(
                engine: engine, script: script, platform: "wy",
                info: musicInfo(for: track), track: track,
                wantedQuality: wantedQuality, silent: silent,
                validates: validates, seen: seenURLs)
            attempts += attempt.attempts
            if var hit = attempt.resolved {
                scriptPenalty[script.id] = 0
                hit.switched = !failedScripts.isEmpty
                hit.previousFailure = failure
                // 成功才写地址缓存，键是「请求档位」，对齐 LX-Y 的 id_quality。
                if !silent {
                    MusicURLCache.store(
                        trackID: track.id, quality: wantedQuality, url: hit.url,
                        scriptID: script.id)
                }
                return commit(hit, track: track, silent: silent)
            }
            if let error = attempt.error { failure = error }
            if attempt.scriptFailed { failedScripts.insert(script.id) }
            if attempt.fatal {
                scriptPenalty[script.id, default: 0] += 1
            } else {
                scriptPenalty[script.id] = 0
            }
        }

        // 预解析（silent）不能写 lastError：解析的是下一首，写进去会让
        // 主播放失败时显示一段与当前歌曲无关的文案。
        guard !silent else { return nil }
        if let failure {
            self.lastError = String(
                localized: "所有音源均不可用（已试 \(attempts) 次）：\(failure)")
        } else {
            self.lastError = String(localized: "所有音源均不可用（已试 \(attempts) 次）")
        }
        return nil
    }

    private struct QualityAttempt {
        var resolved: LxResolvedURL?
        var attempts: Int
        var scriptFailed: Bool
        /// 超时、限流、连不上——这个源当前就是不可用，再问下一档只会
        /// 再等一个完整超时。这类失败还会让脚本站时降权。
        var fatal: Bool = false
        var error: String?
    }

    /// 在某个平台上按音质从高到低逐档试。脚本对每一档的拒绝都记进诊断，
    /// 这样「为什么这首歌只有 128k」能直接翻到是哪一档报了什么错。
    private func tryQualities(
        engine: LxEngine, script: LxScript, platform: String,
        info: [String: Any], track: Track, wantedQuality: String,
        silent: Bool = false,
        validates: Bool = false,
        seen: Set<String> = []
    ) async -> QualityAttempt {
        let candidates = qualityCandidates(for: engine, platform: platform, wanted: wantedQuality)
        guard !candidates.isEmpty else {
            let declared = engine.qualities(for: platform).joined(separator: "/")
            let message = declared.isEmpty
                ? String(localized: "脚本没有为\(platformLabel(platform))声明音质")
                : String(localized: "脚本只声明了 \(declared)，无法匹配请求档位")
            if !silent {
                PlaybackDiagnostics.shared.note(
                    trackID: track.id, script: script.name,
                    quality: "\(platformLabel(platform)) -", error: message)
            }
            return QualityAttempt(resolved: nil, attempts: 0, scriptFailed: false, error: message)
        }

        var attempts = 0
        var last: String?
        // 同源内逐级降档（对应 LX-Y 的 qualities.slice(1) 递归），
        // 只有限流会提前跳出、交给换源。
        for quality in candidates {
            if Task.isCancelled { break }
            attempts += 1
            do {
                let raw = try await Self.requestURL(
                    engine, platform: platform, info: info, quality: quality)
                guard let url = normalized(raw) else {
                    last = LxError.noURL("地址不合法").localizedDescription
                    if !silent {
                        PlaybackDiagnostics.shared.note(
                            trackID: track.id, script: script.name,
                            quality: "\(platformLabel(platform)) \(quality)", error: last)
                    }
                    continue
                }
                // 对齐 LX-Y：进入失败策略后，每个候选地址都要先验证能不能播。
                // 首次取链不验（多一次往返会拖慢起播），只有「上一档地址
                // 打不开」的重试才验——这时的目的就是把死链挡在播放器外面。
                if validates, !(await Self.isPlayable(url)) {
                    last = String(localized: "地址不可播放")
                    if !silent {
                        PlaybackDiagnostics.shared.note(
                            trackID: track.id, script: script.name,
                            quality: "\(platformLabel(platform)) \(quality)", error: last)
                    }
                    continue
                }
                // 同一个地址不重复试（对齐 LX-Y 的 triedUrls）。
                if seen.contains(url.absoluteString) {
                    last = String(localized: "地址重复")
                    continue
                }
                let servedRank = PlaybackDiagnostics.Report.rank(quality)
                let wantedRank = PlaybackDiagnostics.Report.rank(wantedQuality)
                let degraded: Bool
                if let servedRank, let wantedRank {
                    degraded = servedRank < wantedRank
                } else {
                    degraded = quality != wantedQuality
                }
                if !silent {
                    PlaybackDiagnostics.shared.note(
                        trackID: track.id, script: script.name,
                        quality: "\(platformLabel(platform)) \(quality)")
                }
                return QualityAttempt(
                    resolved: LxResolvedURL(
                        url: url,
                        scriptName: script.name,
                        scriptID: script.id,
                        platform: platform,
                        quality: quality,
                        switched: false,
                        degraded: degraded,
                        attemptCount: attempts),
                    attempts: attempts,
                    scriptFailed: false,
                    error: nil)
            } catch {
                last = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if !silent {
                    PlaybackDiagnostics.shared.note(
                        trackID: track.id, script: script.name,
                        quality: "\(platformLabel(platform)) \(quality)", error: last)
                }
                // 超时/限流/连不上：换下一档只会再等一个完整超时。万象
                // 单次就是 15 秒，两档 30 秒，用户听到的是「点了半天不响」。
                // 这类失败直接换源，让下一个脚本立刻有机会。
                if Self.isFatalForScript(last) {
                    return QualityAttempt(
                        resolved: nil, attempts: attempts, scriptFailed: true,
                        fatal: true, error: last)
                }
                continue
            }
        }

        return QualityAttempt(
            resolved: nil, attempts: attempts, scriptFailed: true, error: last)
    }

    /// 地址能否播放：HEAD 探测，2xx/3xx 可播，405 视为支持。
    ///
    /// 对齐 LX-Y 的 `validateAudioUrl`。只在失败策略里用，不参与首次
    /// 取链，所以不会拖慢正常起播。
    private static func isPlayable(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            if http.statusCode == 405 { return true }
            return (200..<400).contains(http.statusCode)
        } catch {
            // 超时不判死：网络抖一下就丢掉候选地址，反而会让本该能播的
            // 歌被判失败。交给播放器去试。
            return true
        }
    }

    /// 单次取链的硬超时。
    ///
    /// 脚本内部的 HTTP 超时由脚本自己定（聆澜 15 秒、聚合源还会串行试
    /// 好几个接口）。JSC 在串行队列上同步执行，请求一旦挂住，调用方只能
    /// 干等——用户看到的就是「点了播放，十几秒没动静」。这里给 8 秒上限，
    /// 到点就当作这个源失败，立刻换下一个。底层请求会在后台自然结束，
    /// 不再阻塞播放。
    private static func requestURL(
        _ engine: LxEngine, platform: String, info: [String: Any], quality: String
    ) async throws -> String {
        let gate = LxRequestGate()
        return try await withCheckedThrowingContinuation { continuation in
            Task {
                do {
                    let value = try await engine.musicURL(
                        platform: platform, info: info, quality: quality)
                    gate.resume(continuation, value: value, failureReason: nil)
                } catch {
                    let message = (error as? LocalizedError)?.errorDescription
                        ?? error.localizedDescription
                    gate.resume(continuation, value: nil, failureReason: message)
                }
            }
            // LX-Y 的 PLUGIN_TIMEOUT_MS 是 8000。
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
                gate.resume(continuation, value: nil, failureReason: "请求超时")
            }
        }
    }

    /// 这个错误是否必须立刻换源。
    ///
    /// 对齐 LX-Y 的 `tryGetMusicUrlWithFallback`：只有 `tooManyRequests`
    /// 会直接抛出、交给换源逻辑；**超时和其它失败都要继续降档试**。
    /// 之前把超时也当成「源不可用」直接换源，等于跳过了 LX-Y 的降档链，
    /// 反而更容易播不了。
    static func isFatalForScript(_ message: String?) -> Bool {
        let text = message?.lowercased() ?? ""
        return text.contains("频繁") || text.contains("限流")
            || text.contains("rate limit") || text.contains("429")
            || text.contains("too many")
    }

    private func commit(_ hit: LxResolvedURL, track: Track, silent: Bool = false) -> LxResolvedURL {
        // 预解析成功只记住「哪个源好用」，不要改当前这首歌的展示信息：
        // 「播放信息」里那行脚本名会突然变成下一首的源，用户看起来就像
        // 当前歌曲换了音源。
        lastGoodScriptID = hit.scriptID
        lastGoodScriptName = hit.scriptName
        guard !silent else { return hit }
        lastUsedScriptName = hit.scriptName
        lastUsedQuality = hit.quality
        lastError = nil
        return hit
    }

    private func platformLabel(_ platform: String) -> String {
        switch platform {
        case "wy": return "网易云"
        case "tx": return "QQ"
        case "kw", "kg": return "酷狗"
        case "mg": return "咪咕"
        default: return platform
        }
    }

    /// App 启动后的预热：把已启用脚本的 JS 引擎先跑起来。
    ///
    /// 脚本初始化并不便宜——有的源要连着换两三个 token，冷启动三到八秒。
    /// 等用户点播放再初始化，表现就是「点了半天不出声」。这里提前执行，
    /// 首次播放直接命中已加载的引擎。
    func warmUp() async {
        LxScriptStore.shared.load()
        let scripts = LxScriptStore.shared.enabledScripts
        guard !scripts.isEmpty else { return }
        // 串行，绝不并发：启用几十个脚本时同时起几十个 JSContext，
        // 内存和 CPU 都会爆。按音源链顺序来，用户最可能用到的先就绪，
        // 其余的在后台一个接一个加载。
        for script in scripts {
            if Task.isCancelled { return }
            _ = try? await loadEngine(for: script)
        }
    }

    /// 重新加载并预热指定脚本：脚本 init 时会跑它自带的更新检查
    /// （lx 标准机制：自检发现新版会 send updateAlert 上报宿主）。
    /// mode 决定上报后弹窗挂哪：手动检查挂音源页，启动检查挂主窗口。
    func reloadAndWarmup(scriptID: String, mode: LxUpdateCenter.Presentation) async {
        // 只有进入检查会话的音源才允许弹更新提示：手动检查、开启自动
        // 检查后的启动检查会登记；普通预热触发的上报一律静默。
        await MainActor.run {
            LxUpdateCenter.shared.beginCheckSession(scriptID: scriptID, mode: mode)
        }
        unload(scriptID: scriptID)
        let script = LxScriptStore.shared.scripts.first(where: { $0.id == scriptID })
        guard let script else { return }
        _ = try? await loadEngine(for: script)
    }

    /// 设置页里切换脚本后调用，下一次播放重新加载。
    func invalidateEngines() {
        engines.values.forEach { $0.shutdown() }
        engines.removeAll()
        loadingTasks.removeAll()
    }

    func unload(scriptID: String) {
        engines.removeValue(forKey: scriptID)?.shutdown()
        loadingTasks.removeValue(forKey: scriptID)
    }

    // MARK: - 内部

    private func orderedScripts() -> [LxScript] {
        // 基本按用户排的顺序，但把「本次会话连续超时 2 次」的脚本挪到
        // 队尾：万象这类源单次超时 15 秒，每首歌都先问它一遍，用户就是
        // 一直在等。只做临时降权，不改存储里的顺序；它成功一次立刻恢复。
        let scripts = LxScriptStore.shared.enabledScripts
        var healthy: [LxScript] = []
        var penalized: [LxScript] = []
        for script in scripts {
            if (scriptPenalty[script.id] ?? 0) >= 2 {
                penalized.append(script)
            } else {
                healthy.append(script)
            }
        }
        return healthy + penalized
    }

    private func loadEngine(for script: LxScript) async throws -> LxEngine {
        if let existing = engines[script.id] { return existing }
        if let task = loadingTasks[script.id] { return try await task.value }

        let task = Task<LxEngine, Error> {
            let engine = try LxEngine(script: script)
            // 脚本自检发现新版本（lx 标准 showUpdateAlert）→ 转发到
            // 存储层的发布属性，设置页监听后弹更新提示。
            engine.onUpdateAlert = { scriptID, scriptName, log, updateURL in
                Task { @MainActor in
                    LxUpdateCenter.shared.handleReport(LxScriptUpdateReport(
                        scriptID: scriptID,
                        scriptName: scriptName,
                        log: log,
                        updateURL: updateURL))
                }
            }
            // 15 秒对齐旧版播放器：有的源初始化要连拿两三个 token，10 秒
            // 在移动网络下经常卡在边界上，表现就是「每首歌都要等十秒然后
            // 失败」。引擎的 JS 操作都在自有串行队列，不占主线程。
            _ = try await engine.load(timeout: 15)
            return engine
        }
        loadingTasks[script.id] = task
        do {
            let engine = try await task.value
            engines[script.id] = engine
            loadingTasks[script.id] = nil
            return engine
        } catch {
            loadingTasks[script.id] = nil
            throw error
        }
    }

    /// 平台各自的音质声明不一样：QQ 源常见 128k/320k/flac，酷狗还有
    /// 192k。按脚本对当前平台上报的档位过滤，别拿网易云的档位去问酷狗。
    private func qualityCandidates(
        for engine: LxEngine, platform: String, wanted: String
    ) -> [String] {
        // 脚本上报的档位大小写并不统一（`FLAC` / `320K` 都见过），先归一化。
        // 以前严格按小写比对：声明写成大写时与 qualityRank 没有交集，
        // 候选为空 → 一次都不问脚本 → 「已试 0 次」。
        let declared = Set(engine.qualities(for: platform).map { $0.lowercased() })
        let preferred = wanted.lowercased()
        var list = Self.qualityRank.filter { declared.isEmpty || declared.contains($0) }
        if !list.contains(preferred), declared.isEmpty || declared.contains(preferred) {
            list.insert(preferred, at: 0)
        }
        if let start = Self.qualityRank.firstIndex(of: preferred) {
            let lower = Self.qualityRank[start...]
            let filtered = lower.filter { list.contains($0) }
            if !filtered.isEmpty { list = filtered }
        }
        // 对齐 LX-Y 的 getPlayQuality + tryGetMusicUrlWithFallback：
        // 从偏好档开始，把脚本声明支持的更低档全部排进去，逐级试到成功。
        // 以前只留两档是自创的折中，结果 flac 和 320k 都失败时直接换源，
        // 而 LX-Y 会继续试 192k / 128k——同一首歌它放得出来，我们放不出来。
        return list.isEmpty ? [preferred] : list
    }

    /// kumone 的音质档位映射成 LX 的码率标识。
    private var preferredQuality: String {
        switch SettingsManager.shared.audioQuality {
        case .standard: return "128k"
        case .higher: return "192k"
        case .exhigh: return "320k"
        case .lossless: return "flac"
        case .hires: return "flac24bit"
        }
    }

    /// 把 kumone 的音质档位（standard / higher / …）换成 LX 的码率标识。
    /// 下载队列传进来的是 `AudioQuality.rawValue`，不是 320k 这种写法。
    nonisolated static func lxQuality(from level: String) -> String {
        switch level.lowercased() {
        case "standard": return "128k"
        case "higher": return "192k"
        case "exhigh": return "320k"
        case "lossless": return "flac"
        case "hires": return "flac24bit"
        default: return level
        }
    }

    /// 把脚本实际给的音质映射回 kumone 的档位。
    ///
    /// 离线库按 `AudioQuality` 排序、按它决定「能不能用这一档播放」，
    /// 直接把 `flac`/`320k` 存进去会排在所有档位之外，下载完也读不到。
    nonisolated static func audioQuality(from lxQuality: String) -> AudioQuality {
        switch lxQuality.lowercased() {
        case "master", "atmos_plus", "atmos", "hires", "flac24bit": return .hires
        case "flac": return .lossless
        case "320k": return .exhigh
        case "192k": return .higher
        default: return .standard
        }
    }

    /// 按平台构造脚本要的 `musicInfo`。
    ///
    /// 网易云直接用歌曲 id；QQ 要数字 songmid（和 `strMediaMid`），酷狗要
    /// FileHash。字段名对齐 LX 的 `MusicInfo`，脚本内部就是按这些键取值。
    private func musicInfo(for track: Track, ref: LxTrackRef? = nil) -> [String: Any] {
        let source = ref?.platform ?? "wy"
        let songmid = ref?.songmid ?? "\(track.id)"
        let name = ref.map { $0.name.isEmpty ? track.name : $0.name } ?? track.name
        let singer: String
        if let ref, !ref.singer.isEmpty {
            singer = ref.singer
        } else {
            singer = track.artists.map(\.name).joined(separator: " / ")
        }
        let albumName = ref.map { $0.albumName.isEmpty ? track.album.name : $0.albumName }
            ?? track.album.name
        let cover = ref?.coverURL ?? track.album.picUrl ?? ""
        let durationMS = ref.map { $0.durationMS > 0 ? $0.durationMS : track.durationMS }
            ?? track.durationMS
        let seconds = max(0, durationMS / 1000)
        let interval = String(format: "%02d:%02d", seconds / 60, seconds % 60)

        func size(_ kbps: Int) -> String {
            let bytes = Double(durationMS) / 1000 * Double(kbps) * 1000 / 8
            return String(format: "%.2fMB", bytes / 1024 / 1024)
        }
        var info: [String: Any] = [
            "name": name,
            "singer": singer,
            "source": source,
            "songmid": songmid,
            "musicId": songmid,
            "id": "\(source)_\(songmid)",
            "interval": interval,
            "albumName": albumName,
            "img": cover,
            "typeUrl": [:],
            "types": [
                ["type": "128k", "size": size(128), "br": 128000],
                ["type": "320k", "size": size(320), "br": 320000],
                ["type": "flac", "size": size(900), "br": 900000],
            ],
            "_types": [
                "128k": ["size": size(128), "br": 128000],
                "320k": ["size": size(320), "br": 320000],
                "flac": ["size": size(900), "br": 900000],
            ],
        ]
        switch source {
        case "tx":
            info["strMediaMid"] = ref?.mediaMid ?? songmid
            if let albumID = ref?.albumID { info["albumId"] = albumID }
        case "kw", "kg":
            info["hash"] = songmid
            info["duration"] = seconds
            if let albumID = ref?.albumID {
                info["albumId"] = albumID
                info["albumAudioId"] = albumID
            }
        default:
            info["albumId"] = track.album.id
        }
        return info
    }

    private func normalized(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("http"), text.count <= 4096 else { return nil }
        // 不改写协议：第三方音源的 CDN 很多只监听 http，强行升级成 https
        // 会让一个本来能播的地址直接连不上。
        let url = URL(string: text)
            ?? URL(string: text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text)
        // 加密容器（kgm/mflac/mgg/ncm…）AVPlayer 解不了，当作无效地址换源。
        if let ext = url?.pathExtension.lowercased(), Self.encryptedExtensions.contains(ext) {
            return nil
        }
        return url
    }

    private static let encryptedExtensions: Set<String> = [
        "mflac", "mflac0", "mgg", "mgg0", "mgg1", "ncm",
        "kgm", "kgma", "kgg", "vpr", "kwm", "kwl", "kwb",
        "kwmv", "kwac", "kwring", "kwshort",
    ]
}

/// 取链请求的一次性闸门：超时和真实结果只会生效一次。
private final class LxRequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func resume(
        _ continuation: CheckedContinuation<String, Error>,
        value: String?,
        failureReason: String?
    ) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        // `Result<String, String>` 会撞上「String 不是 Error」的编译错误，
        // 这里直接按参数收发，失败在闸门里包成 LxError（对 `Error`）。
        if let value {
            continuation.resume(returning: value)
        } else {
            continuation.resume(throwing: LxError.noURL(failureReason ?? "未知错误"))
        }
    }
}

