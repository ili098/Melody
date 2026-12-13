import Foundation

/// 歌词来源平台。跨平台匹配与「当前歌词来自哪里」都读它。
enum LyricPlatform: String, Codable, CaseIterable, Identifiable {
    case netease
    case qqmusic
    case kugou
    /// Apple Music 的 TTML 歌词。不进默认平台顺序，由「允许请求 Apple
    /// Music TTML 歌词」单独开关控制；开启时优先请求，失败再走平台匹配。
    case appleMusic
    /// AMLL TTML 库的歌词。优先于 Apple Music，由「在线 TTML 歌词」开关控制。
    case amll

    var id: String { rawValue }

    /// 默认优先级。QQ / 酷狗的歌词几乎都带逐字时间，排在最前；网易云
    /// 有大量只有整行时间的旧词，放最后兜底。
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

/// Apple Music 歌词服务端默认地址。导入音源文件时会读取同一个地址。
enum AppleMusicEndpoint {
    static let defaultAPIOrigin = "https://source.shiqianjiang.cn"
}

/// 当前上屏歌词的出处，用于歌词页角标和播放信息。
struct LyricOrigin: Equatable {
    let platform: LyricPlatform?
    let format: LyricTextFormat
    /// 自动平移过的毫秒数（正数表示歌词整体后移）。
    let timeShiftMS: Int
    /// 非平台来源的显示名，优先于 platform。
    var providerName: String? = nil
    /// 这份歌词是否真的有逐字时间。TTML 也可能是行级（Apple 卡密返回的
    /// 多数是行级），不能因为格式是 TTML 就在角标上写「逐字」。
    var wordTimed: Bool? = nil

    var isVerbatim: Bool { wordTimed ?? format.isVerbatim }

    var displayText: String {
        let name = providerName ?? platform?.shortTitle ?? "本地歌词"
        return isVerbatim ? "\(name) · 逐字" : name
    }
}

/// 一次歌词匹配的设置快照。解析在后台 actor 上跑，不能直接读主线程的设置。
struct LyricMatchOptions {
    var enabled: Bool
    var preferVerbatim: Bool
    var platforms: [LyricPlatform]
    /// 开启后先向 Apple Music 取 TTML，命中就直接用，失败再走平台匹配。
    var appleTTML: Bool = false
    /// 开启后先向 AMLL TTML 库取词，优先级高于 Apple Music。
    var amllTTML: Bool = false
    /// TTML 没有自带翻译时，从网易云 / QQ 的翻译行按时间对齐合并进来。
    var mergeTranslation: Bool = false
    /// 聆澜卡密，只用于 Apple 歌词接口。
    var appleCard: String = ""
    /// 聆澜服务端地址；导入音源文件时读取，空串用默认地址。
    var appleAPIOrigin: String = ""

    static let legacy = LyricMatchOptions(
        enabled: false, preferVerbatim: true, platforms: [.netease])
}

/// 平台搜索返回的候选项，已归一化成同一套字段。
struct LyricCandidate {
    let platform: LyricPlatform
    /// 平台主键：网易云 / QQ 是数字 id，酷狗是 hash。
    let identifier: String
    let title: String
    let artist: String
    let album: String
    let durationMS: Int
}

/// 跨平台歌词匹配的打分与校验。
///
/// 打分规则搬自 splayer-next 的 `pickBestCandidate`：先保证「同一首歌」，
/// 再用歌名、歌手、专辑、时长加权排序，避免把翻唱 / Live 版歌词贴上来。
enum LyricMatching {
    /// 子串命中时短串占长串的最低长度比，过低视为巧合。
    private static let nameContainMinRatio = 0.34
    /// 候选时长与歌曲时长差超过它，直接判定不是同一首。
    private static let durationFarMS = 20_000
    /// 时长接近的容差。
    private static let durationCloseMS = 5_000

    /// 去掉空白、标点、大小写，只留下文字和数字。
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

    /// 候选列表里挑最匹配当前歌曲的那一个，没有合格候选时返回 nil。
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
                // 原声带 / 单曲版常常把歌名当前缀，再加一长串副标题，
                // 例如「Self Love (Spider-Man: Across the Spider-Verse)」。
                // 这时长度比会掉到 0.2 以下，但前缀完全一致，仍是同一首。
                let prefixed = name.hasPrefix(trackName) || trackName.hasPrefix(name)
                guard longer > 0,
                      Double(shorter) / Double(longer) >= nameContainMinRatio || prefixed else { continue }
            }
            guard !durationFar(candidate.durationMS, trackDuration) else { continue }

            let artist = artistMatch(candidate: candidate.artist, trackArtists: trackArtists)
            // 歌曲有歌手信息时，候选必须命中至少一个，否则同名异歌手会被误配。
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

    /// 只比较有实际文字的行，制作人名单一类不参与版本判断。
    private static func comparableLines(_ lines: [LyricLine]) -> [(time: TimeInterval, text: String)] {
        let credit = #"^(作词|作曲|编曲|制作|混音|母带|录音|吉他|贝斯|鼓|弦乐|和声|监制|出品|发行|OP|SP)\s*[:：]"#
        return lines.compactMap { line in
            let normalized = normalize(line.text)
            guard normalized.count >= 2 else { return nil }
            if line.text.range(of: credit, options: .regularExpression) != nil { return nil }
            return (line.time, normalized)
        }
    }

    /// 两行文字的相似度，0…1。整行包含时按长度比折算，否则走编辑距离。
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

    /// 候选是否与基准歌词是同一个版本。
    ///
    /// 逐行找时间最近的对应行，文字够像才算命中；命中比例过低直接拒绝，
    /// 命中但整体有时间差时给出校正量（最多 10 秒），对齐后再上屏。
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
            // 0.34 是「同一句、个别字不同」的下限。以前定 0.42，中文歌词
            // 里一处断句差异就会掉到线下，QQ / 酷狗候选被整批拒绝，最后
            // 永远只剩网易云那份整行 LRC。
            guard similarity(line.text, nearest.text) >= 0.34 else { continue }
            matched += 1
            offsets.append(nearest.time - line.time)
        }
        let ratio = Double(matched) / Double(base.count)
        // 0.30：基准歌词可能只有前半段逐字、后半段整行，能对上的比例
        // 本来就不高；再卡 0.45 等于把完整的别家歌词全挡回去。
        guard ratio >= 0.30 else { return nil }
        let shift = median(offsets)
        // 同一首歌换个母带，整体差多少行都对得上，差值也几乎是同一个数；
        // 剪过的版本（前奏变长、多一段 rap）差值会散开，这时按中位数
        // 一平移，只会让后半段更歪。差值不够集中就当两个版本，拒绝。
        let consistent = Double(offsets.filter { abs($0 - shift) <= 0.6 }.count)
            / Double(offsets.count)
        guard consistent >= 0.5 else { return nil }
        guard abs(shift) <= 10 else { return nil }
        guard abs(shift) > 0.7 else { return (candidate, 0) }
        return (shifted(candidate, by: -shift), shift)
    }

    /// 整体平移歌词，逐字时间一起移，否则高亮会和声音错位。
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
