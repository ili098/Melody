import Foundation

enum LyricPlatform: String, Codable, CaseIterable, Identifiable {
    case netease
    case qqmusic
    case kugou
    case appleMusic
    case amll

    var id: String { rawValue }

    static let defaultOrder: [LyricPlatform] = [.qqmusic, .kugou, .netease]

    var title: String {
        switch self {
        case .netease: return "网易云音乐"
        case .qqmusic: return "QQ 音乐"
        case .kugou: return "酷狗音乐"
        case .appleMusic: return "Apple Music"
        case .amll: return "AMLL TTML"
        }
    }

    var shortTitle: String {
        switch self {
        case .netease: return "网易云"
        case .qqmusic: return "QQ 音乐"
        case .kugou: return "酷狗"
        case .appleMusic: return "Apple Music"
        case .amll: return "AMLL"
        }
    }

    var symbol: String {
        switch self {
        case .netease: return "cloud"
        case .qqmusic: return "music.note"
        case .kugou: return "waveform"
        case .appleMusic: return "apple.logo"
        case .amll: return "text.quote"
        }
    }
}

struct LyricOrigin: Equatable {
    let platform: LyricPlatform?
    let format: LyricTextFormat
    let timeShiftMS: Int
    var providerName: String? = nil
    var wordTimed: Bool? = nil

    var isVerbatim: Bool { wordTimed ?? format.isVerbatim }

    var displayText: String {
        let name = providerName ?? platform?.shortTitle ?? "本地歌词"
        return isVerbatim ? "\(name) · 逐字" : name
    }
}

struct LyricMatchOptions {
    var enabled: Bool
    var preferVerbatim: Bool
    var platforms: [LyricPlatform]
    var appleTTML: Bool = false
    var amllTTML: Bool = false
    var mergeTranslation: Bool = false
    var appleCard: String = ""
    var appleAPIOrigin: String = ""

    static let legacy = LyricMatchOptions(
        enabled: false, preferVerbatim: true, platforms: [.netease])
}

struct LyricCandidate {
    let platform: LyricPlatform
    let identifier: String
    let title: String
    let artist: String
    let album: String
    let durationMS: Int
}

///
enum LyricMatching {
    private static let nameContainMinRatio = 0.34
    private static let durationFarMS = 20_000
    private static let durationCloseMS = 5_000

    static func normalize(_ text: String?) -> String {
        guard let text else { return "" }
        return String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func splitArtists(_ text: String?) -> [String] {
        (text ?? "")
            .split(whereSeparator: { "、&;，,/|·・".contains($0) })
            .map { normalize(String($0)) }
            .filter { !$0.isEmpty }
    }

    private static func bothContains(_ left: String, _ right: String) -> Bool {
        !left.isEmpty && !right.isEmpty && (left.contains(right) || right.contains(left))
    }

    private static func artistMatch(candidate: String?, trackArtists: [String]) -> (exact: Bool, contains: Bool) {
        guard !trackArtists.isEmpty, let candidate else { return (false, false) }
        let full = normalize(candidate)
        let parts = splitArtists(candidate)
        guard !full.isEmpty else { return (false, false) }
        if trackArtists.contains(full) || parts.contains(where: { trackArtists.contains($0) }) {
            return (true, false)
        }
        let contains = trackArtists.contains { artist in
            artist.count >= 2
                && (bothContains(full, artist)
                    || parts.contains(where: { bothContains($0, artist) }))
        }
        return (false, contains)
    }

    private static func durationClose(_ left: Int, _ right: Int) -> Bool {
        left > 0 && right > 0 && abs(left - right) <= durationCloseMS
    }

    private static func durationFar(_ left: Int, _ right: Int) -> Bool {
        left > 0 && right > 0 && abs(left - right) > durationFarMS
    }

    static func pickBest(_ candidates: [LyricCandidate], for track: Track) -> LyricCandidate? {
        let trackName = normalize(track.name)
        let trackArtists = track.artists.map { normalize($0.name) }.filter { !$0.isEmpty }
        let trackAlbum = normalize(track.album.name)
        let trackDuration = track.durationMS

        var best: LyricCandidate?
        var bestScore = 0

        for candidate in candidates {
            let name = normalize(candidate.title)
            let album = normalize(candidate.album)
            let nameExact = !name.isEmpty && name == trackName
            if !nameExact {
                guard bothContains(name, trackName) else { continue }
                let longer = max(name.count, trackName.count)
                let shorter = min(name.count, trackName.count)
                let prefixed = name.hasPrefix(trackName) || trackName.hasPrefix(name)
                guard longer > 0,
                      Double(shorter) / Double(longer) >= nameContainMinRatio || prefixed else { continue }
            }
            guard !durationFar(candidate.durationMS, trackDuration) else { continue }

            let artist = artistMatch(candidate: candidate.artist, trackArtists: trackArtists)
            if !trackArtists.isEmpty, !artist.exact, !artist.contains { continue }

            var score = nameExact ? 10 : 4
            if artist.exact { score += 5 } else if artist.contains { score += 2 }
            if !trackAlbum.isEmpty, album == trackAlbum { score += 2 }
            if durationClose(candidate.durationMS, trackDuration) { score += 3 }
            if score > bestScore {
                bestScore = score
                best = candidate
            }
        }
        return best
    }

    private static func comparableLines(_ lines: [LyricLine]) -> [(time: TimeInterval, text: String)] {
        let credit = #"^(作词|作曲|编曲|制作|混音|母带|录音|吉他|贝斯|鼓|弦乐|和声|监制|出品|发行|OP|SP)\s*[:：]"#
        return lines.compactMap { line in
            let normalized = normalize(line.text)
            guard normalized.count >= 2 else { return nil }
            if line.text.range(of: credit, options: .regularExpression) != nil { return nil }
            return (line.time, normalized)
        }
    }

    static func similarity(_ left: String, _ right: String) -> Double {
        if left == right { return 1 }
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        let a = Array(left)
        let b = Array(right)
        if left.contains(right) || right.contains(left) {
            return Double(min(a.count, b.count)) / Double(max(a.count, b.count))
        }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        let distance = previous[b.count]
        return 1 - Double(distance) / Double(max(a.count, b.count))
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    ///
    static func verify(
        baseline: ParsedLyrics,
        candidate: ParsedLyrics
    ) -> (lyrics: ParsedLyrics, shift: TimeInterval)? {
        let base = Array(comparableLines(baseline.lines).prefix(100))
        let other = comparableLines(candidate.lines)
        guard base.count >= 4, other.count >= 4 else { return nil }

        var offsets: [Double] = []
        var matched = 0
        for line in base {
            var nearest: (time: TimeInterval, text: String)?
            for item in other {
                if let current = nearest, abs(current.time - line.time) <= abs(item.time - line.time) { continue }
                nearest = item
            }
            guard let nearest, abs(nearest.time - line.time) <= 6 else { continue }
            guard similarity(line.text, nearest.text) >= 0.34 else { continue }
            matched += 1
            offsets.append(nearest.time - line.time)
        }
        let ratio = Double(matched) / Double(base.count)
        guard ratio >= 0.30 else { return nil }
        let shift = median(offsets)
        let consistent = Double(offsets.filter { abs($0 - shift) <= 0.6 }.count)
            / Double(offsets.count)
        guard consistent >= 0.5 else { return nil }
        guard abs(shift) <= 10 else { return nil }
        guard abs(shift) > 0.7 else { return (candidate, 0) }
        return (shifted(candidate, by: -shift), shift)
    }

    static func shifted(_ lyrics: ParsedLyrics, by delta: TimeInterval) -> ParsedLyrics {
        guard delta != 0 else { return lyrics }
        var copy = lyrics
        copy.lines = lyrics.lines.map { line in
            LyricLine(
                id: line.id,
                time: max(0, line.time + delta),
                end: max(0, line.end + delta),
                text: line.text,
                translation: line.translation,
                romaji: line.romaji,
                furigana: line.furigana,
                words: line.words?.map {
                    LyricWord(text: $0.text, start: max(0, $0.start + delta), duration: $0.duration)
                })
        }
        return copy
    }
}
