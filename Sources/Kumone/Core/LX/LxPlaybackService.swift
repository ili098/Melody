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

        // 策略：先换源、后降级。
        //
        // 第一轮：每个脚本只试偏好音质，失败直接换下一个脚本——脚本失败
        // 通常是它的接口挂了而不是这首歌缺音质，先换个源比在同一个脚本里
        // 一路降到 128k 更符合预期。
        // 第二轮：全部脚本的偏好音质都失败后，回头按完整降级链
        // （320k → 128k…）重试；第一轮试过的脚本没有降过级，继续参与。
        // 30 秒总预算：装得下两轮（初始化最长 10 秒 + 取链 20 秒），
        // 以前 15 秒连第一个脚本的初始化加第二个脚本的开头都装不下，
        // 第二个脚本永远没机会——表现就是「已试 0 次」。
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        var failedScripts: Set<String> = []
        var attempts = 0
        var crossRefs: [LxTrackRef]?
        var crossPlatformSearched = false

        rounds: for round in 0..<2 {
            for script in scripts {
                if Task.isCancelled { return nil }
                if excluding.contains(script.id) { continue }
                if ContinuousClock.now >= deadline {
                    lastError = String(localized: "音源响应超时，请检查脚本或网络")
                    break rounds
                }

                let engine: LxEngine
                do {
                    engine = try await loadEngine(for: script)
                } catch {
                    lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    failedScripts.insert(script.id)
                    // 加载失败也算一次尝试：以前这里不计数，脚本全部初始化
                    // 失败时界面会显示「已试 0 次」，把真实原因藏起来了。
                    attempts += 1
                    PlaybackDiagnostics.shared.note(
                        trackID: track.id, script: script.name, quality: "-", error: lastError
                    )
                    continue
                }

                var scriptFailed = false

                // 1. 网易云：歌曲 id 本来就有，不需要先搜。
                if engine.supports("wy") {
                    let attempt = await tryQualities(
                        engine: engine, script: script, platform: "wy",
                        ref: nil, track: track,
                        wantedQuality: wantedQuality,
                        degradedChain: round > 0)
                    attempts += attempt.attempts
                    if var hit = attempt.resolved {
                        hit.switched = !failedScripts.isEmpty
                        return commit(hit, track: track)
                    }
                    if attempt.scriptFailed { scriptFailed = true }
                    if let error = attempt.error { lastError = error }
                } else {
                    lastError = String(localized: "\(script.name) 未声明网易云音源")
                }

                // 2. 跨平台：网易云拿不到时，搜 QQ / 酷狗换主键再问脚本。
                //    脚本得自己声明支持该平台，否则它内部的接口表里没有。
                if !crossPlatformSearched {
                    crossPlatformSearched = true
                    crossRefs = await LxCrossPlatform.search(track)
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
                        ref: ref, track: track,
                        wantedQuality: wantedQuality,
                        degradedChain: round > 0)
                    attempts += attempt.attempts
                    if var hit = attempt.resolved {
                        hit.switched = !failedScripts.isEmpty
                        return commit(hit, track: track)
                    }
                    if attempt.scriptFailed { scriptFailed = true }
                    if let error = attempt.error { lastError = error }
                }

                if scriptFailed { failedScripts.insert(script.id) }
            }

            // 第二轮不再清空引擎：脚本刚在第一轮初始化成功，重执行一遍
            // 白等 10 秒还会把 30 秒预算烧光。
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

    /// 在某个平台上逐档试音质。
    ///
    /// - Parameter degradedChain: `false`（第一轮）只试偏好音质这一档；
    ///   `true`（第二轮）按完整降级链从高到低试。先换源、后降级。
    private func tryQualities(
        engine: LxEngine, script: LxScript, platform: String,
        ref: LxTrackRef?, track: Track, wantedQuality: String,
        degradedChain: Bool
    ) async -> QualityAttempt {
        var attempts = 0
        var last: String?
        let chain = qualityCandidates(for: engine, platform: platform, wanted: wantedQuality)
        let candidates = degradedChain ? chain : Array(chain.prefix(1))

        for quality in candidates {
            if Task.isCancelled {
                return QualityAttempt(resolved: nil, attempts: attempts, scriptFailed: false, error: last)
            }
            attempts += 1
            do {
                // 每档各自构造 musicInfo：请求的音质要同步写进 types/_types，
                // 降级到下一档时歌曲元数据得跟着这一档走。
                let raw = try await engine.musicURL(
                    platform: platform,
                    info: musicInfo(for: track, ref: ref, quality: quality),
                    quality: quality)
                guard let url = normalized(raw) else {
                    last = LxError.noURL("地址不合法").localizedDescription
                    PlaybackDiagnostics.shared.note(
                        trackID: track.id, script: script.name,
                        quality: "\(platformLabel(platform)) \(quality)", error: last)
                    continue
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
                last = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                PlaybackDiagnostics.shared.note(
                    trackID: track.id, script: script.name,
                    quality: "\(platformLabel(platform)) \(quality)", error: last)
                continue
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
            // 在移动网络下容易卡在边界上。脚本注入与所有 JS 交互都在
            // 引擎自有串行队列上执行（对齐 WellMusic，不跳 MainActor）。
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
        for engine: LxEngine, platform: String, wanted: String
    ) -> [String] {
        let declared = Set(engine.qualities(for: platform))
        let preferred = wanted
        var list = Self.qualityRank.filter { declared.isEmpty || declared.contains($0) }
        if !list.contains(preferred), declared.isEmpty || declared.contains(preferred) {
            list.insert(preferred, at: 0)
        }
        // 偏好音质不在声明里时，从比它低的那一档开始，别越降越高。
        if let start = Self.qualityRank.firstIndex(of: preferred) {
            let lower = Self.qualityRank[start...]
            let filtered = lower.filter { list.contains($0) }
            if !filtered.isEmpty { return filtered }
        }
        return list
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
    /// `quality` 会同步补进 types/_types：部分脚本按 musicInfo.types 过滤
    /// 可请求的音质，请求的档位不在表里时脚本直接报「接口不存在」。
    private func musicInfo(for track: Track, ref: LxTrackRef? = nil,
                           quality: String = "128k") -> [String: Any] {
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
        // id 必须是纯歌曲 id（对齐 WellMusic / 官方 LX）：脚本拿它拼接口
        // 参数，拼上平台前缀的复合 id 会把整条请求带坏。
        var types: [[String: Any]] = [
            ["type": "128k", "size": size(128), "br": 128000],
            ["type": "320k", "size": size(320), "br": 320000],
            ["type": "flac", "size": size(900), "br": 900000],
        ]
        let kbps: Int
        switch quality {
        case "128k": kbps = 128
        case "192k": kbps = 192
        case "320k": kbps = 320
        case "flac": kbps = 900
        default: kbps = 1400
        }
        if !types.contains(where: { ($0["type"] as? String) == quality }) {
            types.insert(["type": quality, "size": size(kbps), "br": kbps * 1000], at: 0)
        }
        var info: [String: Any] = [
            "name": name,
            "singer": singer,
            "source": source,
            "songmid": songmid,
            "musicId": songmid,
            "id": songmid,
            "interval": interval,
            "albumName": albumName,
            "img": cover,
            "typeUrl": [:],
            "types": types,
            "_types": [
                "128k": ["size": size(128), "br": 128000],
                "320k": ["size": size(320), "br": 320000],
                "flac": ["size": size(900), "br": 900000],
                quality: ["size": size(kbps), "br": kbps * 1000],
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
        let https = text.replacingOccurrences(of: "http://", with: "https://")
        guard let url = URL(string: https) else { return nil }
        // 「只有域名没有路径」的地址按失败处理（对齐 WellMusic 的
        // isPlayableURL）：QQ 对受限歌曲返回空 purl，脚本会拼出
        // https://aqqmusic.tc.qq.com/ 这种光秃秃的域名，交上去播放
        // 必然 10 秒加载超时；得判失败继续换源、降级。
        let path = url.path.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty, path != "/" else { return nil }
        return url
    }
}
