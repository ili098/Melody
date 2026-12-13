import Foundation

/// 最终上屏的一份歌词：解析结果 + 出处。
struct ResolvedLyric {
    let lyrics: ParsedLyrics
    let origin: LyricOrigin
    let rawLRC: String
    let neteaseResponse: LyricResponse?
    /// Apple Music 的原始 TTML，上屏时交给 MelismaKit 还原声部信息。
    let rawTTML: String?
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
        let key = "\(track.id)-\(options.enabled)-\(options.preferVerbatim)-\(options.platforms.map(\.rawValue).joined(separator: ","))-\(options.amllTTML)-\(options.appleTTML)-\(options.mergeTranslation)-\(!options.appleCard.isEmpty)-\(options.appleAPIOrigin)"
        if let cached = cache[key] { return cached }

        let result = await resolveUncached(track: track, options: options)
        if let result { cache[key] = result }
        return result
    }

    private func resolveUncached(track: Track, options: LyricMatchOptions) async -> ResolvedLyric? {
        // Apple 只有行级时间（没有逐字）时先记下，不直接上屏：让平台那份
        // 逐字歌词先有机会命中。平台全都没词时才拿它兜底，不至于整首空白。
        var appleFallback: ProviderLyric?
        #if os(iOS)
        // 优先级：AMLL TTML → Apple Music TTML → 用户平台顺序。
        // AMLL 先取一份带对唱/伴唱的文档；取不到再走 Apple；两者都失败
        // 才落到下面的平台匹配。TTML 没有翻译时按设置从平台翻译行补。
        if options.amllTTML,
           let amll = await Self.amllLyrics(track: track) {
            return wrap(await Self.enrich(amll, track: track, options: options), track: track)
        }
        if options.appleTTML,
           let apple = await Self.appleLyrics(track: track, options: options) {
            if apple.lyrics.hasWordTiming {
                return wrap(await Self.enrich(apple, track: track, options: options), track: track)
            }
            appleFallback = apple
        }
        #endif

        guard options.enabled else {
            if let legacy = await LyricProviders.netease(track: track) {
                return wrap(legacy, track: track)
            }
            if let appleFallback {
                return wrap(
                    await Self.enrich(appleFallback, track: track, options: options),
                    track: track)
            }
            return nil
        }

        let platforms = options.platforms.isEmpty
            ? LyricPlatform.allCases.filter { $0 != .appleMusic && $0 != .amll }
            : options.platforms
        let base = await LyricProviders.netease(track: track)
        // 网易云拿到逐字歌词时可以直接收工——但这只在「网易云本来就排在
        // 第一位」时成立。别的平台排在前面还走这条捷径，等于把用户设的
        // 优先级和「逐字优先」一起架空：明明 QQ / 酷狗有更好的逐字词，
        // 上屏的却永远是网易云。
        if let base, base.isVerbatim, platforms.first == .netease { return wrap(base, track: track) }

        var candidates: [ProviderLyric] = []
        if let base { candidates.append(base) }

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

        // 按 id 取不到时，网易云也走一次搜索，别让整首歌没词。
        if base == nil, let netease = await matchWithoutBaseline(.netease, track: track) {
            candidates.append(netease)
        }

        guard !candidates.isEmpty else {
            if let appleFallback {
                return wrap(
                    await Self.enrich(appleFallback, track: track, options: options),
                    track: track)
            }
            return nil
        }

        let verified = candidates.compactMap { candidate -> ProviderLyric? in
            // 自己平台的原始歌词不需要校验；别家歌词要和它比对。
            let needsCheck = candidate.platform != .netease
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
                providerName: candidate.providerName,
                rawTTML: candidate.rawTTML)
        }

        // 校验只会拒绝「不同版本」，全被拒时仍保留自己平台那份。
        let pool = verified.isEmpty ? candidates.filter { $0.platform == .netease } : verified
        guard let best = pool.min(by: { rank($0, options: options, platforms: platforms)
            < rank($1, options: options, platforms: platforms) }) else {
            // 平台全都没词：退回 Apple 那份行级 TTML，别让这首彻底没歌词。
            if let appleFallback {
                return wrap(
                    await Self.enrich(appleFallback, track: track, options: options),
                    track: track)
            }
            return nil
        }
        return wrap(best, track: track)
    }

    /// AMLL 优先源：取不到就交给 Apple / 平台兜底。
    #if os(iOS)
    private static func amllLyrics(track: Track) async -> ProviderLyric? {
        await withDeadline(seconds: 6) {
            guard let resolution = await TTMLProvider.resolve(track: track) else { return nil }
            let parsed = TTMLProvider.parsed(from: resolution.document)
            guard !parsed.lines.isEmpty else { return nil }
            return ProviderLyric(
                platform: .amll,
                format: .ttml,
                lyrics: parsed,
                rawLRC: "",
                neteaseResponse: nil,
                providerName: "AMLL TTML",
                rawTTML: resolution.text)
        }
    }

    /// Apple 取词带硬超时：超时返回 nil，让调用方立刻回落其它平台。
    private static func appleLyrics(
        track: Track, options: LyricMatchOptions
    ) async -> ProviderLyric? {
        await withDeadline(seconds: 8) {
            await AppleMusicLyrics.resolve(
                track: track, card: options.appleCard, apiOrigin: options.appleAPIOrigin)
        }
    }
    #endif

    /// TTML 没带翻译时，从平台翻译行补齐；补齐链路最多 6 秒，超时保留原文。
    private static func enrich(
        _ provider: ProviderLyric, track: Track, options: LyricMatchOptions
    ) async -> ProviderLyric {
        guard options.mergeTranslation else { return provider }
        if let merged = await withDeadline(seconds: 6, {
            await LyricTranslationMerger.enrich(provider, track: track)
        }) {
            return merged
        }
        return provider
    }

    private static func withDeadline<T>(
        seconds: Double, _ work: @escaping () async -> T?
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// 按平台搜索 → 打分挑最佳 → 取歌词。
    ///
    /// `nonisolated`：只是发网络请求、不碰 actor 状态，这样 QQ 和酷狗
    /// 才会真的并行搜；否则 actor 会把两个请求排成一前一后。
    private nonisolated func match(_ platform: LyricPlatform, track: Track) async -> ProviderLyric? {
        let keyword = searchKeyword(track)
        guard !keyword.isEmpty else { return nil }
        switch platform {
        case .netease:
            guard let best = await bestCandidate(platform, track: track) else { return nil }
            return await LyricProviders.netease(identifier: best.identifier)
        case .qqmusic:
            guard let best = await bestCandidate(platform, track: track) else { return nil }
            return await LyricProviders.qqLyric(
                identifier: best.identifier,
                title: best.title,
                artist: best.artist,
                album: best.album,
                durationMS: best.durationMS)
        case .kugou:
            guard let best = await bestCandidate(platform, track: track) else { return nil }
            return await LyricProviders.kugouLyric(
                identifier: best.identifier,
                title: best.title,
                durationMS: best.durationMS)
        case .appleMusic:
            // Apple 需要卡密和开关快照，统一走 resolveUncached 里的前置请求。
            return nil
        case .amll:
            // AMLL 也走 resolveUncached 的前置优先级，不参与平台匹配。
            return nil
        }
    }

    private nonisolated func matchWithoutBaseline(_ platform: LyricPlatform, track: Track) async -> ProviderLyric? {
        await match(platform, track: track)
    }

    private nonisolated func bestCandidate(_ platform: LyricPlatform, track: Track) async -> LyricCandidate? {
        // 先按「歌名 + 歌手」搜。歌手写法不一致（feat.、英文名、多个歌手
        // 用顿号连写）时这一步会一条都搜不到，再退回纯歌名补一次——
        // 反正后面还有歌手和时长两重校验，不会因此贴上翻唱。
        let combined = searchKeyword(track)
        if let best = await candidateSearch(platform, keyword: combined, track: track) {
            return best
        }
        guard !track.name.isEmpty, combined != track.name else { return nil }
        return await candidateSearch(platform, keyword: track.name, track: track)
    }

    private nonisolated func candidateSearch(
        _ platform: LyricPlatform, keyword: String, track: Track
    ) async -> LyricCandidate? {
        let candidates: [LyricCandidate]
        switch platform {
        case .netease:
            candidates = await LyricProviders.neteaseCandidates(keyword: keyword)
        case .qqmusic:
            candidates = await LyricProviders.qqCandidates(keyword: keyword)
        case .kugou:
            candidates = await LyricProviders.kugouCandidates(keyword: keyword)
        case .appleMusic:
            return nil
        case .amll:
            return nil
        }
        return LyricMatching.pickBest(candidates, for: track)
    }

    private nonisolated func searchKeyword(_ track: Track) -> String {
        ([track.name] + track.artists.map(\.name))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func rank(_ lyric: ProviderLyric, options: LyricMatchOptions, platforms: [LyricPlatform]) -> Int {
        let order = platforms.firstIndex(of: lyric.platform) ?? platforms.count
        // 档位：逐字 > 整行。开启「逐字优先」时档位压过来源顺序；
        // 关闭后一律按来源顺序。
        let tier = options.preferVerbatim && !lyric.isVerbatim ? 1 : 0
        return tier * 100 + order
    }

    private func wrap(_ lyric: ProviderLyric, track: Track) -> ResolvedLyric {
        // 平台给的歌词常常带着「作词：」「编曲：」「出品：」这类制作名单，
        // 有的还压在歌名那一行上。上屏前按 SPlayer 的规则把头尾的元数据清掉。
        var lyrics = lyric.lyrics
        let stripped = LyricMetadataStripper.strip(
            lyrics.lines,
            title: track.name,
            artists: track.artists.map(\.name))
        let changed = stripped.count != lyrics.lines.count
        if changed { lyrics.lines = stripped }
        return ResolvedLyric(
            lyrics: lyrics,
            origin: LyricOrigin(
                platform: lyric.platform,
                format: lyric.format,
                timeShiftMS: lyric.timeShift.isFinite
                    ? Int((min(max(lyric.timeShift, -600), 600) * 1000).rounded())
                    : 0,
                providerName: lyric.providerName,
                wordTimed: lyrics.hasWordTiming),
            rawLRC: changed ? LyricsParser.lrcText(from: stripped) : lyric.rawLRC,
            neteaseResponse: lyric.neteaseResponse,
            rawTTML: lyric.rawTTML)
    }
}
