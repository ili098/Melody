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
        // 上一次的失败文案不能带进这一次：调用方在返回 nil 时用 lastError
        // 覆盖界面，陈旧的值会让「已试 0 次」一直挂在播放信息里。
        lastError = nil
        // 排除集盖住全部脚本时清空：单脚本用户第一次直链播放失败就会被
        // 拉黑，不清空的话之后每次解析一次都不问脚本。
        var excluded = excluding
        if scripts.allSatisfy({ excluded.contains($0.id) }) { excluded = [] }

        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        var failedScripts: Set<String> = []
        var attempts = 0

        // 一个脚本问一次，谁给地址就用谁；不再做音质阶梯、跨平台和第二轮。
        for script in scripts {
            if Task.isCancelled { return nil }
            if excluded.contains(script.id) { continue }
            if ContinuousClock.now >= deadline {
                lastError = String(localized: "音源响应超时，请检查脚本或网络")
                break
            }

            let engine: LxEngine
            do {
                engine = try await loadEngine(for: script)
            } catch {
                // 初始化失败也要计数，否则全部超时时会报「已试 0 次」。
                attempts += 1
                lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                failedScripts.insert(script.id)
                PlaybackDiagnostics.shared.note(
                    trackID: track.id, script: script.name, quality: "-", error: lastError)
                continue
            }
            if Task.isCancelled { return nil }

            guard engine.supports("wy") else {
                lastError = String(localized: "\(script.name) 未声明网易云音源")
                continue
            }

            let attempt = await tryQualities(
                engine: engine, script: script, platform: "wy",
                info: musicInfo(for: track), track: track,
                wantedQuality: wantedQuality)
            attempts += attempt.attempts
            if var hit = attempt.resolved {
                hit.switched = !failedScripts.isEmpty
                return commit(hit, track: track)
            }
            if let error = attempt.error { lastError = error }
            if attempt.scriptFailed { failedScripts.insert(script.id) }
        }

        if let lastError {
            self.lastError = String(
                localized: "所有音源均不可用（已试 \(attempts) 次）：\(lastError)")
        } else {
            self.lastError = String(localized: "所有音源均不可用（已试 \(attempts) 次）")
        }
        return nil
    }

    /// 一次平台请求的结果。
    private struct QualityAttempt {
        var resolved: LxResolvedURL?
        var attempts: Int
        var scriptFailed: Bool
        var error: String?
    }

    /// 在某个平台上按音质从高到低逐档试。脚本对每一档的拒绝都记进诊断，
    /// 这样「为什么这首歌只有 128k」能直接翻到是哪一档报了什么错。
    private func tryQualities(
        engine: LxEngine, script: LxScript, platform: String,
        info: [String: Any], track: Track, wantedQuality: String
    ) async -> QualityAttempt {
        let candidates = qualityCandidates(for: engine, platform: platform, wanted: wantedQuality)
        guard let quality = candidates.first else {
            let declared = engine.qualities(for: platform).joined(separator: "/")
            let message = declared.isEmpty
                ? String(localized: "脚本没有为\(platformLabel(platform))声明音质")
                : String(localized: "脚本只声明了 \(declared)，无法匹配请求档位")
            PlaybackDiagnostics.shared.note(
                trackID: track.id, script: script.name,
                quality: "\(platformLabel(platform)) -", error: message)
            return QualityAttempt(resolved: nil, attempts: 0, scriptFailed: false, error: message)
        }
        if Task.isCancelled {
            return QualityAttempt(resolved: nil, attempts: 0, scriptFailed: false, error: nil)
        }
        do {
            let raw = try await engine.musicURL(
                platform: platform, info: info, quality: quality)
            guard let url = normalized(raw) else {
                let message = LxError.noURL("地址不合法").localizedDescription
                PlaybackDiagnostics.shared.note(
                    trackID: track.id, script: script.name,
                    quality: "\(platformLabel(platform)) \(quality)", error: message)
                return QualityAttempt(
                    resolved: nil, attempts: 1, scriptFailed: true, error: message)
            }
            let servedRank = PlaybackDiagnostics.Report.rank(quality)
            let wantedRank = PlaybackDiagnostics.Report.rank(wantedQuality)
            let degraded: Bool
            if let servedRank, let wantedRank {
                degraded = servedRank < wantedRank
            } else {
                degraded = quality != wantedQuality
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
                    attemptCount: 1),
                attempts: 1,
                scriptFailed: false,
                error: nil)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            PlaybackDiagnostics.shared.note(
                trackID: track.id, script: script.name,
                quality: "\(platformLabel(platform)) \(quality)", error: message)
            return QualityAttempt(
                resolved: nil, attempts: 1, scriptFailed: true, error: message)
        }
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
        // 每个脚本只问一次，取最高的可用档位；声明与名单没有交集时按偏好
        // 问一次，绝不返回空数组。
        return list.first.map { [$0] } ?? [preferred]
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
