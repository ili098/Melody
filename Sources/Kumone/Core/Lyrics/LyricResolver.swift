import Foundation

struct ResolvedLyric {
    let lyrics: ParsedLyrics
    let origin: LyricOrigin
    let rawLRC: String
    let neteaseResponse: LyricResponse?
    let rawTTML: String?
}

///
///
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
        var appleFallback: ProviderLyric?
        #if os(iOS)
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
            // Smart matching off: take lyrics from the first platform only.
            if let first = options.platforms.first, first != .netease,
               let matched = await match(first, track: track) {
                return wrap(matched, track: track)
            }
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

        let pool = verified.isEmpty ? candidates.filter { $0.platform == .netease } : verified
        guard let best = pool.min(by: { rank($0, options: options, platforms: platforms)
            < rank($1, options: options, platforms: platforms) }) else {
            if let appleFallback {
                return wrap(
                    await Self.enrich(appleFallback, track: track, options: options),
                    track: track)
            }
            return nil
        }
        return wrap(best, track: track)
    }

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

    private static func appleLyrics(
        track: Track, options: LyricMatchOptions
    ) async -> ProviderLyric? {
        await withDeadline(seconds: 8) {
            await AppleMusicLyrics.resolve(
                track: track, card: options.appleCard, apiOrigin: options.appleAPIOrigin)
        }
    }
    #endif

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

    ///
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
            return nil
        case .amll:
            return nil
        }
    }

    private nonisolated func matchWithoutBaseline(_ platform: LyricPlatform, track: Track) async -> ProviderLyric? {
        await match(platform, track: track)
    }

    private nonisolated func bestCandidate(_ platform: LyricPlatform, track: Track) async -> LyricCandidate? {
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
        let tier = options.preferVerbatim && !lyric.isVerbatim ? 1 : 0
        return tier * 100 + order
    }

    private func wrap(_ lyric: ProviderLyric, track: Track) -> ResolvedLyric {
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
