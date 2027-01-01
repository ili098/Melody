import Foundation

///
@MainActor
final class LxPlaybackService {
    static let shared = LxPlaybackService()

    private var lastGoodScriptID: String?
    private var lastGoodScriptName: String?
    private var scriptPenalty: [String: Int] = [:]
    private var engines: [String: LxEngine] = [:]
    private var loadingTasks: [String: Task<LxEngine, Error>] = [:]

    private(set) var lastError: String?
    private(set) var lastUsedScriptName: String?
    private(set) var lastUsedQuality: String?

    static let qualityRank = [
        "master", "atmos_plus", "atmos", "hires",
        "flac24bit", "flac", "320k", "192k", "128k",
    ]

    var hasEnabledScript: Bool {
        !LxScriptStore.shared.enabledScripts.isEmpty
    }

    ///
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
        if !silent { lastError = nil }

        //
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
        var excluded = excluding
        if scripts.allSatisfy({ excluded.contains($0.id) }) { excluded = [] }
        let candidates = scripts.filter { !excluded.contains($0.id) }
        guard !candidates.isEmpty else {
            if !silent { lastError = String(localized: "所有音源均不可用") }
            return nil
        }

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
        var fatal: Bool = false
        var error: String?
    }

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
                if validates, !(await Self.isPlayable(url)) {
                    last = String(localized: "地址不可播放")
                    if !silent {
                        PlaybackDiagnostics.shared.note(
                            trackID: track.id, script: script.name,
                            quality: "\(platformLabel(platform)) \(quality)", error: last)
                    }
                    continue
                }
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

    ///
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
            return true
        }
    }

    ///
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
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
                gate.resume(continuation, value: nil, failureReason: "请求超时")
            }
        }
    }

    ///
    static func isFatalForScript(_ message: String?) -> Bool {
        let text = message?.lowercased() ?? ""
        return text.contains("频繁") || text.contains("限流")
            || text.contains("rate limit") || text.contains("429")
            || text.contains("too many")
    }

    private func commit(_ hit: LxResolvedURL, track: Track, silent: Bool = false) -> LxResolvedURL {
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

    ///
    func warmUp() async {
        LxScriptStore.shared.load()
        let scripts = LxScriptStore.shared.enabledScripts
        guard !scripts.isEmpty else { return }
        for script in scripts {
            if Task.isCancelled { return }
            _ = try? await loadEngine(for: script)
        }
    }

    func reloadAndWarmup(scriptID: String, mode: LxUpdateCenter.Presentation) async {
        await MainActor.run {
            LxUpdateCenter.shared.beginCheckSession(scriptID: scriptID, mode: mode)
        }
        unload(scriptID: scriptID)
        let script = LxScriptStore.shared.scripts.first(where: { $0.id == scriptID })
        guard let script else { return }
        _ = try? await loadEngine(for: script)
    }

    func invalidateEngines() {
        engines.values.forEach { $0.shutdown() }
        engines.removeAll()
        loadingTasks.removeAll()
    }

    func unload(scriptID: String) {
        engines.removeValue(forKey: scriptID)?.shutdown()
        loadingTasks.removeValue(forKey: scriptID)
    }


    private func orderedScripts() -> [LxScript] {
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
            engine.onUpdateAlert = { scriptID, scriptName, log, updateURL in
                Task { @MainActor in
                    LxUpdateCenter.shared.handleReport(LxScriptUpdateReport(
                        scriptID: scriptID,
                        scriptName: scriptName,
                        log: log,
                        updateURL: updateURL))
                }
            }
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

    private func qualityCandidates(
        for engine: LxEngine, platform: String, wanted: String
    ) -> [String] {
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
        return list.isEmpty ? [preferred] : list
    }

    private var preferredQuality: String {
        switch SettingsManager.shared.audioQuality {
        case .standard: return "128k"
        case .higher: return "192k"
        case .exhigh: return "320k"
        case .lossless: return "flac"
        case .hires: return "flac24bit"
        }
    }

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

    ///
    nonisolated static func audioQuality(from lxQuality: String) -> AudioQuality {
        switch lxQuality.lowercased() {
        case "master", "atmos_plus", "atmos", "hires", "flac24bit": return .hires
        case "flac": return .lossless
        case "320k": return .exhigh
        case "192k": return .higher
        default: return .standard
        }
    }

    ///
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
        let url = URL(string: text)
            ?? URL(string: text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text)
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
        if let value {
            continuation.resume(returning: value)
        } else {
            continuation.resume(throwing: LxError.noURL(failureReason ?? "未知错误"))
        }
    }
}

