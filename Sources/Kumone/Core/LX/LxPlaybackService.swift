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
    /// 已加载的脚本实例，避免每首歌都重新执行一遍脚本。
    private var engines: [String: LxEngine] = [:]
    private var loadingTasks: [String: Task<LxEngine, Error>] = [:]

    private(set) var lastError: String?
    private(set) var lastUsedScriptName: String?
    private(set) var lastUsedQuality: String?

    /// 限流冷却截止时间。脚本背后的中转接口普遍按「每 60 秒 N 次」限流，
    /// 打满之后继续请求只会把窗口一直顶住——所有歌一起失败，用户体感
    /// 就是「怎么都播不了，只能等」。
    private var rateLimitedUntil: Date?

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
                    quality requestedQuality: String? = nil) async -> LxResolvedURL? {
        let wantedQuality = requestedQuality ?? preferredQuality
        LxScriptStore.shared.load()
        let scripts = orderedScripts()
        guard !scripts.isEmpty else {
            lastError = LxError.noSource.localizedDescription
            return nil
        }
        // 冷却期内直接返回，别再向已经限流的接口发请求。
        if let until = rateLimitedUntil {
            let remaining = Int(ceil(until.timeIntervalSinceNow))
            if remaining > 0 {
                lastError = String(localized: "音源限流，请 \(remaining) 秒后再试")
                return nil
            }
            rateLimitedUntil = nil
        }
        // 上一次的失败文案不能带进这一次：调用方在返回 nil 时用 `lastError`
        // 覆盖界面，陈旧的值会让「已试 0 次」一直挂在播放信息里。
        lastError = nil
        // 排除集盖住了全部脚本时清空重来。调用方会把「给了地址但播放器
        // 打不开」的脚本拉黑，单脚本用户第一次直链失败就会把唯一脚本
        // 排除掉——之后每次解析都在循环里 continue，一次都不问脚本，
        // 界面显示「所有音源均不可用（已试 0 次）」且没有原因。
        var excluded = excluding
        if !scripts.isEmpty, scripts.allSatisfy({ excluded.contains($0.id) }) {
            excluded = []
        }

        // 整首歌的总预算。以前每个脚本 × 每档音质都等满 20 秒，脚本接口
        // 一挂，用户要盯着转圈一两分钟才看到失败。宁可明确报「音源超时」。
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        var failedScripts: Set<String> = []
        /// 已经明确返回限流的脚本：第二轮的「重来一次」对它们没有意义，
        /// 只会再打一次已经满了的接口。
        var rateLimitedScripts: Set<String> = []
        /// 引擎没加载起来（网络抖动 / 初始化超时）的脚本。只有它们值得
        /// 第二轮再试；脚本明确回了「没有地址」时再问一遍只是白费额度。
        var unreachableScripts: Set<String> = []
        var attempts = 0
        var crossRefs: [LxTrackRef]?
        var crossPlatformSearched = false

        // 两轮：第二轮针对瞬时故障（接口抖动 / token 过期）再试一次。
        rounds: for round in 0..<2 {
            for script in scripts {
                if Task.isCancelled { return nil }
                if excluded.contains(script.id) { continue }
                if rateLimitedScripts.contains(script.id) { continue }
                // 第二轮只重试「连引擎都没起来」的脚本。
                if round == 1, !unreachableScripts.contains(script.id) { continue }
                if ContinuousClock.now >= deadline {
                    lastError = String(localized: "音源响应超时，请检查脚本或网络")
                    break rounds
                }

                let engine: LxEngine
                do {
                    engine = try await loadEngine(for: script)
                } catch {
                    // 初始化失败也要计数：以前这里不计，脚本全部加载超时
                    // 时界面会报「已试 0 次」，看起来像一次都没试过。
                    attempts += 1
                    lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    failedScripts.insert(script.id)
                    unreachableScripts.insert(script.id)
                    PlaybackDiagnostics.shared.note(
                        trackID: track.id, script: script.name, quality: "-", error: lastError
                    )
                    continue
                }
                // 加载引擎可能花上十秒。用户切歌后不在这里停手，就会接着
                // 往脚本里打请求——切得越快，浪费的额度越多。
                if Task.isCancelled { return nil }

                var scriptFailed = false
                var scriptRateLimited = false

                // 1. 网易云：歌曲 id 本来就有，不需要先搜。
                if engine.supports("wy") {
                    let attempt = await tryQualities(
                        engine: engine, script: script, platform: "wy",
                        info: musicInfo(for: track), track: track,
                        wantedQuality: wantedQuality)
                    attempts += attempt.attempts
                    if var hit = attempt.resolved {
                        hit.switched = !failedScripts.isEmpty
                        return commit(hit, track: track)
                    }
                    if attempt.scriptFailed { scriptFailed = true }
                    if let error = attempt.error { lastError = error }
                    if attempt.rateLimited { scriptRateLimited = true }
                    if Task.isCancelled { return nil }
                } else {
                    lastError = String(localized: "\(script.name) 未声明网易云音源")
                }

                // 这个脚本的来源已经限流：换档位、换平台都救不了，直接换下一个
                // 脚本；只有一个脚本时立即可报「限流」，而不是再打十几次。
                if scriptRateLimited {
                    rateLimitedScripts.insert(script.id)
                    failedScripts.insert(script.id)
                    continue
                }

                // 2. 跨平台：网易云拿不到时，搜 QQ / 酷狗换主键再问脚本。
                //    脚本得自己声明支持该平台，否则它内部的接口表里没有。
                if !crossPlatformSearched {
                    crossPlatformSearched = true
                    crossRefs = await LxCrossPlatform.search(track)
                    if Task.isCancelled { return nil }
                }
                let refs = (crossRefs ?? []).filter { engine.supports($0.platform) }
                for ref in refs {
                    if Task.isCancelled { return nil }
                    if ContinuousClock.now >= deadline {
                        lastError = String(localized: "音源响应超时，请检查脚本或网络")
                        break rounds
                    }
                    let attempt = await tryQualities(
                        engine: engine, script: script, platform: ref.platform,
                        info: musicInfo(for: track, ref: ref), track: track,
                        wantedQuality: wantedQuality,
                        compact: true)
                    attempts += attempt.attempts
                    if var hit = attempt.resolved {
                        hit.switched = !failedScripts.isEmpty
                        return commit(hit, track: track)
                    }
                    if attempt.scriptFailed { scriptFailed = true }
                    if let error = attempt.error { lastError = error }
                    if attempt.rateLimited {
                        scriptRateLimited = true
                        break
                    }
                    if Task.isCancelled { return nil }
                }

                if scriptRateLimited {
                    rateLimitedScripts.insert(script.id)
                    failedScripts.insert(script.id)
                    continue
                }
                if scriptFailed { failedScripts.insert(script.id) }
            }

            if round == 0 {
                // 只有「连引擎都没起来」值得第二轮。脚本正常回答却没有地址
                // 时，第二轮只是把同样的答案再问一遍，白烧配额。
                guard !unreachableScripts.isEmpty else { break }
                // 对齐 LX-Y 的 delayRetry：给网络/初始化抖动一点恢复时间。
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return nil }
                // 第二轮前把已加载的脚本丢掉，重新执行（有的脚本会缓存 token）。
                // 必须先 shutdown：只 removeAll 会让旧引擎的微任务泵、定时器
                // 和 HTTP 任务继续跑，反复失败后越积越多，最后连主线程都被拖住。
                engines.values.forEach { $0.shutdown() }
                engines.removeAll()
                loadingTasks.removeAll()
            }
        }

        if rateLimitedUntil != nil {
            // 限流时不要写成「所有音源均不可用」——脚本是好的，只是被
            // 请求频率挡住了，过几秒就能恢复。
            self.lastError = String(
                localized: "音源限流，请稍等几秒再试：\(lastError ?? "请求过于频繁")")
        } else if let lastError {
            self.lastError = String(
                localized: "所有音源均不可用（已试 \(attempts) 次）：\(lastError)")
        } else {
            // 一次请求都没发出去。把脚本声明的平台/档位带上，否则界面
            // 只有一个「0 次」，无法判断卡在哪一步。
            let capabilities = scripts.compactMap { script in
                engines[script.id].map { "\(script.name): \($0.capabilitiesDescription)" }
            }.joined(separator: "；")
            self.lastError = capabilities.isEmpty
                ? String(localized: "所有音源均不可用（已试 \(attempts) 次）")
                : String(localized: "所有音源均不可用（已试 \(attempts) 次）：\(capabilities)")
        }
        return nil
    }

    /// 一次平台请求的结果。
    private struct QualityAttempt {
        var resolved: LxResolvedURL?
        var attempts: Int
        var scriptFailed: Bool
        var error: String?
        /// 脚本/中转接口明确回了「限流」。命中后本轮不再对同一个脚本
        /// 发任何请求，冷却期内也不再发。
        var rateLimited: Bool = false
    }

    /// 在某个平台上按音质从高到低逐档试。脚本对每一档的拒绝都记进诊断，
    /// 这样「为什么这首歌只有 128k」能直接翻到是哪一档报了什么错。
    ///
    /// - Parameter compact: 跨平台换源时只问最低档一次。那时目标是「换到
    ///   能播的」而不是音质，失败路径本来就长，逐档问只会把限流额度吃光。
    private func tryQualities(
        engine: LxEngine, script: LxScript, platform: String,
        info: [String: Any], track: Track, wantedQuality: String,
        compact: Bool = false
    ) async -> QualityAttempt {
        var attempts = 0
        var last: String?
        let candidates = qualityCandidates(
            for: engine, platform: platform, wanted: wantedQuality, compact: compact)
        if candidates.isEmpty {
            // 兜底：无论如何都要让「0 次」带上原因，别让界面只剩一个数字。
            let declared = engine.qualities(for: platform).joined(separator: "/")
            let message = declared.isEmpty
                ? String(localized: "脚本没有为\(platformLabel(platform))声明音质")
                : String(localized: "脚本只声明了 \(declared)，无法匹配请求档位")
            PlaybackDiagnostics.shared.note(
                trackID: track.id, script: script.name,
                quality: "\(platformLabel(platform)) -", error: message)
            return QualityAttempt(resolved: nil, attempts: 0, scriptFailed: false, error: message)
        }

        for quality in candidates {
            if Task.isCancelled {
                return QualityAttempt(resolved: nil, attempts: attempts, scriptFailed: false, error: last)
            }
            var retriedRateLimit = false
            while true {
                attempts += 1
                do {
                    let raw = try await engine.musicURL(
                        platform: platform, info: info, quality: quality)
                    guard let url = normalized(raw) else {
                        last = LxError.noURL("地址不合法").localizedDescription
                        PlaybackDiagnostics.shared.note(
                            trackID: track.id, script: script.name,
                            quality: "\(platformLabel(platform)) \(quality)", error: last)
                        break
                    }
                    let servedRank = PlaybackDiagnostics.Report.rank(quality)
                    let wantedRank = PlaybackDiagnostics.Report.rank(wantedQuality)
                    let degraded: Bool
                    if let servedRank, let wantedRank {
                        degraded = servedRank < wantedRank
                    } else {
                        degraded = candidates.first != quality
                    }
                    PlaybackDiagnostics.shared.note(
                        trackID: track.id, script: script.name,
                        quality: "\(platformLabel(platform)) \(quality)")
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
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    last = message
                    PlaybackDiagnostics.shared.note(
                        trackID: track.id, script: script.name,
                        quality: "\(platformLabel(platform)) \(quality)", error: message)
                    // 来源限流：对齐 LX-Y 的 delayRetry——先等 2~6 秒再问同一档
                    // 一次。中转源的窗口按秒滑动，等一下多半就过去了；直接判
                    // 失败会让用户以为整条音源坏了。第二次仍限流才真正收手。
                    if Self.isRateLimited(message) {
                        if !retriedRateLimit {
                            retriedRateLimit = true
                            let delay = Double.random(in: 2...6)
                            ToastCenter.shared.show(
                                String(localized: "音源限流，\(Int(delay)) 秒后自动重试"))
                            PlaybackDiagnostics.shared.note(
                                trackID: track.id, script: script.name,
                                quality: "\(platformLabel(platform)) \(quality)",
                                error: String(localized: "限流，\(Int(delay)) 秒后重试"))
                            try? await Task.sleep(for: .seconds(delay))
                            if Task.isCancelled {
                                return QualityAttempt(
                                    resolved: nil, attempts: attempts,
                                    scriptFailed: false, error: last)
                            }
                            continue
                        }
                        rateLimitedUntil = Date().addingTimeInterval(Self.rateLimitCooldown)
                        return QualityAttempt(
                            resolved: nil, attempts: attempts, scriptFailed: true,
                            error: message, rateLimited: true)
                    }
                    break
                }
            }
        }

        return QualityAttempt(
            resolved: nil, attempts: attempts, scriptFailed: true, error: last)
    }

    private func commit(_ hit: LxResolvedURL, track: Track) -> LxResolvedURL {
        lastGoodScriptID = hit.scriptID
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
        // 串行：多个脚本同时初始化会抢同一个主线程 JSContext，反而把首屏
        // 交互拖住。按音源链顺序来，用户最可能用到的那一个最先就绪。
        for script in scripts {
            if Task.isCancelled { return }
            _ = try? await loadEngine(for: script)
        }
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
        // 严格按用户在音源链里排的顺序试，不做「最近成功优先」的隐式重排：
        // 界面上标着「第 1 顺位」的脚本就必须是真正第一个被请求的。
        LxScriptStore.shared.enabledScripts
    }

    private func loadEngine(for script: LxScript) async throws -> LxEngine {
        if let existing = engines[script.id] { return existing }
        if let task = loadingTasks[script.id] { return try await task.value }

        let task = Task<LxEngine, Error> {
            let engine = try LxEngine(script: script)
            // 10 秒对齐 WellMusic：有的源初始化要连拿两三个 token，8 秒
            // 在移动网络下容易卡在边界上。引擎的所有 JS 操作都在自有
            // 串行队列（对齐 WellMusic），不在主线程跑脚本。
            _ = try await engine.load(timeout: 10)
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
        for engine: LxEngine, platform: String, wanted: String, compact: Bool = false
    ) -> [String] {
        // 脚本上报的档位大小写并不统一（`FLAC` / `320K` 都见过），先归一化。
        // 以前严格按小写比对：声明写成大写时 `declared` 与 qualityRank
        // 没有任何交集，list 为空 → 一次都不问脚本 → 「已试 0 次」。
        let declared = Set(engine.qualities(for: platform).map { $0.lowercased() })
        let preferred = wanted.lowercased()
        var list = Self.qualityRank.filter { declared.isEmpty || declared.contains($0) }
        if !list.contains(preferred), declared.isEmpty || declared.contains(preferred) {
            list.insert(preferred, at: 0)
        }
        // 偏好音质不在声明里时，从比它低的那一档开始，别越降越高。
        if let start = Self.qualityRank.firstIndex(of: preferred) {
            let lower = Self.qualityRank[start...]
            let filtered = lower.filter { list.contains($0) }
            if !filtered.isEmpty { list = filtered }
        }
        // 声明的档位与我们的名单完全没有交集（非标准写法、别家平台的
        // 档位名）：宁可按偏好问一次，让脚本自己决定给不给，也不能返回
        // 空数组把整条取链短路。
        guard let first = list.first else { return [preferred] }
        // 跨平台只是「换到能播的」，直接问最低档，少打一次是一次。
        if compact, let lowest = list.last { return [lowest] }
        // 每轮只打两档：偏好档 + 最低档兜底。
        // 中转源普遍按请求数限流（这个源是 50 次/60 秒）。以前一首歌会把
        // flac/320k/192k/128k 四档全试一遍，再乘上跨平台和两轮，十二次
        // 请求就吃掉近四分之一额度；连着失败几首，整段时间都播不了。
        guard let lowest = list.last, lowest != first else { return [first] }
        return [first, lowest]
    }

    /// 脚本/中转接口的限流提示。命中后本轮不再重试该脚本。
    nonisolated static func isRateLimited(_ message: String) -> Bool {
        let text = message.lowercased()
        return text.contains("频繁") || text.contains("限流") || text.contains("请求过快")
            || text.contains("too many") || text.contains("rate limit")
            || text.contains("throttl") || text.contains("429")
    }

    /// 限流后的冷却时长。窗口一般是一分钟，但脚本自己建议「约 1 秒」，
    /// 立刻重试只会再次撞线——留几秒让窗口滑过去。
    private static let rateLimitCooldown: TimeInterval = 8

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
        let url = URL(string: text.replacingOccurrences(of: "http://", with: "https://"))
        // 加密容器（酷狗 kgm、QQ mflac/mgg、网易 ncm…）AVPlayer 解不了。
        // 交给播放器只会失败一次、把脚本记进黑名单，然后整条链路降级；
        // 在取链层就当作无效地址，直接换下一档/下一个脚本。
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
