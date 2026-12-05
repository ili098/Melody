import Foundation

/// 最终上屏的一份歌词：解析结果 + 出处。
struct ResolvedLyric {
    let lyrics: ParsedLyrics
    let origin: LyricOrigin
    let rawLRC: String
    let neteaseResponse: LyricResponse?
}

/// 跨平台歌词解析。
///
/// 顺序是「先拿自己平台的，再补别的平台」：
/// 1. 网易云按 id 直取，已经是逐字（yrc）就直接用，不再发多余请求；
/// 2. 只有整行 LRC 时，并行搜 QQ / 酷狗，各挑最匹配的一条；
/// 3. 用网易云这份当基准校验版本，文字对不上就丢弃，整体有时间差就平移；
/// 4. 在通过校验的候选里按「逐字优先 → 来源顺序」选一份。
///
/// 这套流程和 splayer-next 的 `resolveVerifiedOnline` 一致，只是把
/// 「先上屏再升级」简化成一次请求后直接给最终结果，避免播放页闪两次。
actor LyricResolver {
    static let shared = LyricResolver()

    private var cache: [String: ResolvedLyric] = [:]

    func resolve(track: Track, options: LyricMatchOptions) async -> ResolvedLyric? {
        let key = "\(track.id)-\(options.enabled)-\(options.preferVerbatim)-\(options.useTTML)-\(options.platforms.map(\.rawValue).joined(separator: ","))"
        if let cached = cache[key] { return cached }

        let result = await resolveUncached(track: track, options: options)
        if let result { cache[key] = result }
        return result
    }

    private func resolveUncached(track: Track, options: LyricMatchOptions) async -> ResolvedLyric? {
        guard options.enabled else {
            guard let legacy = await LyricProviders.netease(track: track) else { return nil }
            return wrap(legacy)
        }

        let platforms = options.platforms.isEmpty ? LyricPlatform.allCases : options.platforms
        let base = await LyricProviders.netease(track: track)
        // 网易云已经给了逐字歌词，又不开 TTML，就没有更好的来源了。
        if let base, base.isVerbatim, !options.useTTML { return wrap(base) }

        var candidates: [ProviderLyric] = []
        if let base { candidates.append(base) }

        // TTML 和平台搜索并行：AMLL 按网易云 id 直取，通常最快。
        let ttmlTask: Task<ProviderLyric?, Never>? = options.useTTML
            ? Task { await LyricProviders.ttml(track: track) }
            : nil

        let others = platforms.filter { $0 != .netease }
        let extra = await withTaskGroup(of: ProviderLyric?.self, returning: [ProviderLyric].self) { group in
            for platform in others {
                group.addTask {
                    await self.match(platform, track: track)
                }
            }
            var found: [ProviderLyric] = []
            for await item in group {
                if let item { found.append(item) }
            }
            return found
        }
        candidates.append(contentsOf: extra)
        if let ttml = await ttmlTask?.value { candidates.append(ttml) }

        // 按 id 取不到时，网易云也走一次搜索，别让整首歌没词。
        if base == nil, let netease = await matchWithoutBaseline(.netease, track: track) {
            candidates.append(netease)
        }

        guard !candidates.isEmpty else { return nil }

        let verified = candidates.compactMap { candidate -> ProviderLyric? in
            // 自己平台的原始歌词不需要校验；TTML 和别家歌词都要和它比对。
            let needsCheck = candidate.format == .ttml || candidate.platform != .netease
            guard needsCheck, let base, !base.lyrics.lines.isEmpty else {
                return candidate
            }
            guard let checked = LyricMatching.verify(
                baseline: base.lyrics, candidate: candidate.lyrics) else { return nil }
            return ProviderLyric(
                platform: candidate.platform,
                format: candidate.format,
                lyrics: checked.lyrics,
                rawLRC: LyricsParser.lrcText(from: checked.lyrics.lines),
                neteaseResponse: nil,
                timeShift: checked.shift,
                providerName: candidate.providerName)
        }

        // 校验只会拒绝「不同版本」，全被拒时仍保留自己平台那份。
        let pool = verified.isEmpty ? candidates.filter { $0.platform == .netease } : verified
        guard let best = pool.min(by: { rank($0, options: options, platforms: platforms)
            < rank($1, options: options, platforms: platforms) }) else { return nil }
        return wrap(best)
    }

    /// 按平台搜索 → 打分挑最佳 → 取歌词。
    private func match(_ platform: LyricPlatform, track: Track) async -> ProviderLyric? {
        let keyword = searchKeyword(track)
        guard !keyword.isEmpty else { return nil }
        switch platform {
        case .netease:
            guard let best = await bestCandidate(platform, keyword: keyword, track: track) else { return nil }
            return await LyricProviders.netease(identifier: best.identifier)
        case .qqmusic:
            guard let best = await bestCandidate(platform, keyword: keyword, track: track) else { return nil }
            return await LyricProviders.qqLyric(
                identifier: best.identifier,
                title: best.title,
                artist: best.artist,
                album: best.album,
                durationMS: best.durationMS)
        case .kugou:
            guard let best = await bestCandidate(platform, keyword: keyword, track: track) else { return nil }
            return await LyricProviders.kugouLyric(
                identifier: best.identifier,
                title: best.title,
                durationMS: best.durationMS)
        }
    }

    private func matchWithoutBaseline(_ platform: LyricPlatform, track: Track) async -> ProviderLyric? {
        await match(platform, track: track)
    }

    private func bestCandidate(_ platform: LyricPlatform, keyword: String, track: Track) async -> LyricCandidate? {
        let candidates: [LyricCandidate]
        switch platform {
        case .netease:
            candidates = await LyricProviders.neteaseCandidates(keyword: keyword)
        case .qqmusic:
            candidates = await LyricProviders.qqCandidates(keyword: keyword)
        case .kugou:
            candidates = await LyricProviders.kugouCandidates(keyword: keyword)
        }
        return LyricMatching.pickBest(candidates, for: track)
    }

    private func searchKeyword(_ track: Track) -> String {
        ([track.name] + track.artists.map(\.name))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func rank(_ lyric: ProviderLyric, options: LyricMatchOptions, platforms: [LyricPlatform]) -> Int {
        let order = platforms.firstIndex(of: lyric.platform) ?? platforms.count
        // 档位：TTML > 逐字 > 整行。开启「逐字优先」时档位压过来源顺序；
        // 关闭后仍让 TTML 置顶（它本身是更细的时间轴），其余按来源顺序。
        let tier: Int
        if lyric.format == .ttml {
            tier = 0
        } else if options.preferVerbatim {
            tier = lyric.isVerbatim ? 1 : 2
        } else {
            tier = 1
        }
        return tier * 100 + order
    }

    private func wrap(_ lyric: ProviderLyric) -> ResolvedLyric {
        ResolvedLyric(
            lyrics: lyric.lyrics,
            origin: LyricOrigin(
                platform: lyric.platform,
                format: lyric.format,
                timeShiftMS: Int((lyric.timeShift * 1000).rounded()),
                providerName: lyric.providerName),
            rawLRC: lyric.rawLRC,
            neteaseResponse: lyric.neteaseResponse)
    }
}
