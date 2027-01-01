import Foundation

enum LyricTranslationMerger {
    private struct SourceLine {
        let time: TimeInterval
        let text: String
        let translation: String
    }

    static func enrich(_ provider: ProviderLyric, track: Track) async -> ProviderLyric {
        guard !provider.lyrics.lines.contains(where: {
            !($0.translation ?? "").isEmpty
        }) else { return provider }

        let source = await translationLines(track: track)
        guard !source.isEmpty else { return provider }

        var lyrics = provider.lyrics
        var merged = 0
        for index in lyrics.lines.indices {
            let line = lyrics.lines[index]
            guard (line.translation ?? "").isEmpty else { continue }
            guard let match = bestMatch(for: line, in: source) else { continue }
            lyrics.lines[index].translation = match.translation
            merged += 1
        }
        guard merged > 0 else { return provider }

        return ProviderLyric(
            platform: provider.platform,
            format: provider.format,
            lyrics: lyrics,
            rawLRC: provider.rawLRC,
            neteaseResponse: provider.neteaseResponse,
            timeShift: provider.timeShift,
            providerName: provider.providerName,
            rawTTML: provider.rawTTML)
    }

    private static func bestMatch(for line: LyricLine, in source: [SourceLine]) -> SourceLine? {
        let text = LyricMatching.normalize(line.text)
        var best: (line: SourceLine, score: Double)?
        for item in source {
            let distance = abs(item.time - line.time)
            guard distance <= 1.6 else { continue }
            let similarity = text.isEmpty
                ? 1
                : LyricMatching.similarity(text, LyricMatching.normalize(item.text))
            guard similarity >= 0.3 else { continue }
            let score = similarity - distance / 10
            if best == nil || score > best!.score {
                best = (item, score)
            }
        }
        return best?.line
    }

    private static func translationLines(track: Track) async -> [SourceLine] {
        if let ncm = await LyricProviders.netease(track: track) {
            let lines = ncm.lyrics.lines.compactMap { line -> SourceLine? in
                guard let translation = line.translation, !translation.isEmpty else {
                    return nil
                }
                return SourceLine(time: line.time, text: line.text, translation: translation)
            }
            if !lines.isEmpty { return lines }
        }

        let keyword = ([track.name] + track.artists.map(\.name))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !keyword.isEmpty,
              let best = LyricMatching.pickBest(
                  await LyricProviders.qqCandidates(keyword: keyword), for: track),
              let qq = await LyricProviders.qqLyric(
                  identifier: best.identifier,
                  title: best.title,
                  artist: best.artist,
                  album: best.album,
                  durationMS: best.durationMS)
        else { return [] }
        return qq.lyrics.lines.compactMap { line -> SourceLine? in
            guard let translation = line.translation, !translation.isEmpty else { return nil }
            return SourceLine(time: line.time, text: line.text, translation: translation)
        }
    }
}
