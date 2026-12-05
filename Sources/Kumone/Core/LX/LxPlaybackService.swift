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
    func resolveURL(for track: Track, excluding: Set<String> = []) async -> LxResolvedURL? {
        LxScriptStore.shared.load()
        let scripts = orderedScripts()
        guard !scripts.isEmpty else {
            lastError = LxError.noSource.localizedDescription
            return nil
        }

        // 两轮：第二轮针对瞬时故障（接口抖动 / token 过期）再试一次。
        // 失败的脚本记在这里，用于判断最终是不是「换了源」。
        var failedScripts: Set<String> = []
        var attempts = 0

        for round in 0..<2 {
            for script in scripts {
                if Task.isCancelled { return nil }
                if excluding.contains(script.id) { continue }

                let engine: LxEngine
                do {
                    engine = try await loadEngine(for: script)
                } catch {
                    lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    failedScripts.insert(script.id)
                    PlaybackDiagnostics.shared.note(
                        trackID: track.id, script: script.name, quality: "-", error: lastError
                    )
                    continue
                }

                guard engine.supports("wy") else {
                    // 脚本活了但没声明网易云：也要记一笔，否则界面上只会
                    // 看到「前一个脚本超时」，不知道后面那个为什么没用上。
                    lastError = String(localized: "\(script.name) 未声明网易云音源")
                    failedScripts.insert(script.id)
                    PlaybackDiagnostics.shared.note(
                        trackID: track.id, script: script.name, quality: "-", error: lastError
                    )
                    continue
                }

                let candidates = qualityCandidates(for: engine)
                for quality in candidates {
                    if Task.isCancelled { return nil }
                    attempts += 1
                    do {
                        let raw = try await engine.musicURL(
                            platform: "wy",
                            info: musicInfo(for: track),
                            quality: quality
                        )
                        guard let url = normalized(raw) else {
                            lastError = LxError.noURL("地址不合法").localizedDescription
                            failedScripts.insert(script.id)
                            PlaybackDiagnostics.shared.note(
                                trackID: track.id, script: script.name, quality: quality, error: lastError
                            )
                            continue
                        }
                        lastGoodScriptID = script.id
                        lastUsedScriptName = script.name
                        lastUsedQuality = quality
                        lastError = nil
                        PlaybackDiagnostics.shared.note(
                            trackID: track.id, script: script.name, quality: quality
                        )
                        let servedRank = PlaybackDiagnostics.Report.rank(quality)
                        let wantedRank = PlaybackDiagnostics.Report.rank(preferredQuality)
                        let degraded: Bool
                        if let servedRank, let wantedRank {
                            degraded = servedRank < wantedRank
                        } else {
                            degraded = candidates.first != quality
                        }
                        return LxResolvedURL(
                            url: url,
                            scriptName: script.name,
                            scriptID: script.id,
                            quality: quality,
                            switched: !failedScripts.isEmpty,
                            degraded: degraded,
                            attemptCount: attempts
                        )
                    } catch {
                        lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        failedScripts.insert(script.id)
                        PlaybackDiagnostics.shared.note(
                            trackID: track.id, script: script.name, quality: quality, error: lastError
                        )
                        continue
                    }
                }
            }

            if round == 0 {
                // 第二轮前把已加载的脚本丢掉，重新执行（有的脚本会缓存 token）。
                engines.removeAll()
            }
        }
        return nil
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

        let task = Task<LxEngine, Error> { @MainActor in
            let engine = try LxEngine(script: script)
            _ = try await engine.load()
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

    private func qualityCandidates(for engine: LxEngine) -> [String] {
        let declared = Set(engine.qualities(for: "wy"))
        let preferred = preferredQuality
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

    private func musicInfo(for track: Track) -> [String: Any] {
        let seconds = max(0, track.durationMS / 1000)
        let interval = String(format: "%02d:%02d", seconds / 60, seconds % 60)
        let singer = track.artists.map(\.name).joined(separator: " / ")
        // 脚本里的 musicInfo 结构与 LX 的 WyMusicInfo 对齐：id 是
        // `wy_<songmid>`，songmid 是纯数字串；_types 里带 br，部分脚本
        // 会拿它拼请求参数。
        func size(_ kbps: Int) -> String {
            let bytes = Double(track.durationMS) / 1000 * Double(kbps) * 1000 / 8
            return String(format: "%.2fMB", bytes / 1024 / 1024)
        }
        return [
            "name": track.name,
            "singer": singer,
            "source": "wy",
            "songmid": "\(track.id)",
            "musicId": "\(track.id)",
            "id": "wy_\(track.id)",
            "interval": interval,
            "albumName": track.album.name,
            "img": track.album.picUrl ?? "",
            "typeUrl": [:],
            "albumId": track.album.id,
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
    }

    private func normalized(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("http"), text.count <= 4096 else { return nil }
        return URL(string: text.replacingOccurrences(of: "http://", with: "https://"))
    }
}
