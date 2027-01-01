import Foundation

/// One timed word (or short run) inside a lyric line. Only the service's own
/// verbatim (`yrc`) timing produces these; an `lrc` line has no word timings
/// at all, so its `words` is nil and the renderer highlights the whole line.
struct LyricWord: Hashable {
    let text: String
    let start: TimeInterval
    let duration: TimeInterval
    var end: TimeInterval { start + duration }

    func replacingText(_ text: String) -> LyricWord {
        LyricWord(text: text, start: start, duration: duration)
    }
}

struct LyricLine: Identifiable, Hashable {
    let id: Int
    let time: TimeInterval
    /// When the line's singing ends: the `yrc` line duration, or for an
    /// `lrc` line the next line's start, capped at six seconds.
    let end: TimeInterval
    let text: String
    var translation: String?
    var romaji: String?
    /// Base text split so each reading sits over the kanji it belongs to.
    /// Nil when there is nothing to annotate.
    var furigana: [RubySegment]?
    /// Per-word timings for karaoke highlighting. Only the service's own
    /// verbatim formats (`yrc`/`qrc`/`krc`) fill these; an `lrc` line has
    /// none, so the renderer highlights the whole line at once.
    var words: [LyricWord]?
}

struct ParsedLyrics: Hashable {
    var lines: [LyricLine] = []
    var isInstrumental = false
    var contributor: String?
    var translationContributor: String?

    var isEmpty: Bool { lines.isEmpty }

    ///
    var hasWordTiming: Bool {
        guard !lines.isEmpty else { return false }
        let timed = lines.filter { ($0.words?.count ?? 0) > 1 }.count
        return timed * 2 >= lines.count
    }

    /// Index of the active line for a playback position.
    func activeIndex(at time: TimeInterval) -> Int? {
        guard !lines.isEmpty else { return nil }
        var low = 0, high = lines.count - 1, result: Int? = nil
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= time {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }
}

enum LyricTextFormat: String, Codable, CaseIterable {
    case yrc
    case qrc
    case krc
    case lrc
    case ttml

    var isVerbatim: Bool { self != .lrc }
}

enum LyricsLoadPhase: Equatable {
    case idle
    case loading
    case loaded
    case empty
}

enum LyricsParser {
    /// Parses an LRC body into (time, text) pairs. Handles multiple timestamps
    /// per line and both `.` / `:` millisecond separators.
    static func parseLRC(_ lrc: String) -> [(time: TimeInterval, text: String)] {
        var result: [(TimeInterval, String)] = []
        let timeTag = #/\[(\d+):(\d+)(?:[.:](\d+))?\]/#

        for rawLine in lrc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let matches = line.matches(of: timeTag)
            guard !matches.isEmpty else { continue }
            guard let lastMatch = matches.last else { continue }
            let content = String(line[lastMatch.range.upperBound...])
                .trimmingCharacters(in: .whitespaces)
            for match in matches {
                let min = Double(match.output.1) ?? 0
                let sec = Double(match.output.2) ?? 0
                var frac = 0.0
                if let msStr = match.output.3, let ms = Double(msStr) {
                    frac = ms / pow(10, Double(msStr.count))
                }
                result.append((min * 60 + sec + frac, content))
            }
        }
        return result.sorted { $0.0 < $1.0 }
    }

    /// Parses the service's verbatim `yrc` lyrics: each content line is
    /// `[lineStartMs,lineDurMs](wStartMs,wDurMs,0)word(...)word…`. JSON metadata
    /// (credits) lines at the top don't match the `[num,num]` head and are
    /// skipped. A blank token — the gap between two words — rides on the word
    /// before it, so the words' text joined is the line's text.
    static func parseYRC(_ yrc: String) -> [LyricLine] {
        let lineTag = #/^\[(\d+),(\d+)\]/#
        let wordTag = #/\((\d+),(\d+),\d+\)([^(]*)/#
        var lines: [LyricLine] = []
        for raw in yrc.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let head = line.firstMatch(of: lineTag) else { continue }
            let lineStart = (Double(head.output.1) ?? 0) / 1000
            let lineDuration = (Double(head.output.2) ?? 0) / 1000
            var words: [LyricWord] = []
            for w in line.matches(of: wordTag) {
                let piece = String(w.output.3)
                if piece.allSatisfy(\.isWhitespace) {
                    if let last = words.indices.last {
                        words[last] = words[last].replacingText(words[last].text + piece)
                    }
                    continue
                }
                let start = (Double(w.output.1) ?? 0) / 1000
                let duration = (Double(w.output.2) ?? 0) / 1000
                words.append(LyricWord(text: piece, start: start, duration: duration))
            }
            if let first = words.indices.first {
                words[first] = words[first].replacingText(
                    String(words[first].text.drop(while: \.isWhitespace)))
            }
            if let last = words.indices.last {
                words[last] = words[last].replacingText(
                    trimmingTrailingWhitespace(words[last].text))
            }
            words.removeAll { $0.text.isEmpty }
            if words.isEmpty {
                let plain = String(line[head.range.upperBound...])
                    .trimmingCharacters(in: .whitespaces)
                guard !plain.isEmpty else { continue }
                let end = lineDuration > 0 ? lineStart + lineDuration : lineStart + 4
                lines.append(
                    LyricLine(id: lines.count, time: lineStart, end: end, text: plain, words: nil))
                continue
            }
            let text = words.map(\.text).joined()
            guard !text.isEmpty else { continue }
            let end = lineDuration > 0 ? lineStart + lineDuration : (words.last?.end ?? lineStart)
            lines.append(LyricLine(id: lines.count, time: lineStart, end: end, text: text, words: words))
        }
        return lines
    }

    static func parseQRC(_ qrc: String) -> [LyricLine] {
        let body = strippingQRCWrapper(qrc)
        let timed = parseTimedWords(body, relative: false)
        let plain = parseLRC(body)
        guard !plain.isEmpty else { return timed }
        if timed.isEmpty {
            return plain.enumerated().map { index, entry in
                LyricLine(
                    id: index,
                    time: entry.time,
                    end: entry.time + 4,
                    text: entry.text)
            }
        }
        var base = ParsedLyrics()
        base.lines = timed
        let full = ParsedLyrics(lines: plain.enumerated().map { index, entry in
            LyricLine(
                id: -1 - index,
                time: entry.time,
                end: entry.time + 4,
                text: entry.text)
        })
        appendMissingLines(full, into: &base)
        base.lines.sort { $0.time < $1.time }
        return base.lines
    }

    static func parseKRC(_ krc: String) -> [LyricLine] {
        parseTimedWords(krc, relative: true)
    }

    /// tuple, and between two tuples, is the previous word's text — so literal
    /// parentheses in the lyric survive (QRC does not escape them).
    private static func parseTimedWords(_ body: String, relative: Bool) -> [LyricLine] {
        let lineTag = #/^\[(\d+),(\d+)\]/#
        let tuple: Regex<(Substring, Substring, Substring)> = relative
            ? #/<(\d+),(\d+)(?:,\d+)?>/#
            : #/\((\d+),(\d+)(?:,\d+)?\)/#
        var lines: [LyricLine] = []
        for raw in body.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let head = line.firstMatch(of: lineTag) else { continue }
            let lineStart = (Double(head.output.1) ?? 0) / 1000
            let lineDuration = (Double(head.output.2) ?? 0) / 1000
            let content = String(line[head.range.upperBound...])
            var words: [LyricWord] = []
            var segmentStart = content.startIndex
            var pending = ""
            for match in content.matches(of: tuple) {
                let text = String(content[segmentStart..<match.range.lowerBound])
                if let last = words.indices.last {
                    if !text.isEmpty {
                        words[last] = words[last].replacingText(words[last].text + text)
                    }
                } else {
                    pending += text
                }
                let rawStart = (Double(match.output.1) ?? 0) / 1000
                let duration = (Double(match.output.2) ?? 0) / 1000
                words.append(LyricWord(
                    text: pending,
                    start: relative ? lineStart + rawStart : rawStart,
                    duration: duration))
                pending = ""
                segmentStart = match.range.upperBound
            }
            if let last = words.indices.last {
                let tail = String(content[segmentStart...])
                if !tail.isEmpty {
                    words[last] = words[last].replacingText(words[last].text + tail)
                }
            }
            if let first = words.indices.first {
                words[first] = words[first].replacingText(
                    String(words[first].text.drop(while: \.isWhitespace)))
            }
            if let last = words.indices.last {
                words[last] = words[last].replacingText(
                    trimmingTrailingWhitespace(words[last].text))
            }
            words.removeAll { $0.text.isEmpty }
            if words.isEmpty {
                let plain = content.trimmingCharacters(in: .whitespaces)
                guard !plain.isEmpty else { continue }
                let end = lineDuration > 0 ? lineStart + lineDuration : lineStart + 4
                lines.append(
                    LyricLine(id: lines.count, time: lineStart, end: end, text: plain, words: nil))
                continue
            }
            let text = words.map(\.text).joined()
            guard !text.isEmpty else { continue }
            let end = lineDuration > 0 ? lineStart + lineDuration : (words.last?.end ?? lineStart)
            lines.append(LyricLine(id: lines.count, time: lineStart, end: end, text: text, words: words))
        }
        return lines
    }

    private static func strippingQRCWrapper(_ body: String) -> String {
        guard let marker = body.range(of: "LyricContent=\"") else { return body }
        let rest = body[marker.upperBound...]
        let end = rest.range(of: #""\s*/>"#, options: .regularExpression)
            ?? rest.range(of: "\"", options: .backwards)
        let content = end.map { String(rest[..<$0.lowerBound]) } ?? String(rest)
        var text = content
            .replacingOccurrences(of: "&#10;", with: "\n")
            .replacingOccurrences(of: "&#13;", with: "\r")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
        if !text.contains("\n") {
            text = text.replacingOccurrences(of: "\\n", with: "\n")
        }
        return text
    }

    static func parse(
        format: LyricTextFormat,
        content: String,
        translation: String? = nil,
        romaji: String? = nil
    ) -> ParsedLyrics {
        var out = ParsedLyrics()
        if format == .ttml { return out }
        var lines: [LyricLine]
        switch format {
        case .yrc:
            lines = parseYRC(content)
        case .qrc:
            lines = parseQRC(content)
            if lines.isEmpty {
                lines = lineLevelLines(
                    from: strippingQRCWrapper(content), isInstrumental: &out.isInstrumental)
            }
        case .krc:
            lines = parseKRC(content)
        case .lrc, .ttml:
            lines = []
        }

        if format == .lrc || lines.isEmpty {
            lines = lineLevelLines(from: content, isInstrumental: &out.isInstrumental)
        }
        guard !lines.isEmpty else { return out }

        merge(translation, into: &lines, keyPath: \.translation)
        merge(romaji, into: &lines, keyPath: \.romaji)
        annotateJapanese(&lines)
        out.lines = lines
        return out
    }

    static func parse(_ response: LyricResponse) -> ParsedLyrics {
        let yrc = (response.yrc?.lyric ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lrc = response.lrc?.lyric ?? ""
        let translation = response.ytlrc?.lyric ?? response.tlyric?.lyric
        let romaji = response.yromalrc?.lyric ?? response.romalrc?.lyric
        var out: ParsedLyrics
        if yrc.isEmpty {
            out = parse(format: .lrc, content: lrc, translation: translation, romaji: romaji)
        } else {
            out = parse(format: .yrc, content: yrc, translation: translation, romaji: romaji)
            if !lrc.isEmpty {
                let full = parse(
                    format: .lrc, content: lrc, translation: translation, romaji: romaji)
                if full.lines.count > out.lines.count {
                    appendMissingLines(full, into: &out)
                }
            }
        }
        if out.lines.isEmpty, !lrc.isEmpty {
            out = parse(format: .lrc, content: lrc, translation: translation, romaji: romaji)
        }
        out.contributor = response.lyricUser?.nickname
        out.translationContributor = response.transUser?.nickname
        return out
    }

    ///
    static func appendMissingLines(_ full: ParsedLyrics, into partial: inout ParsedLyrics) {
        let existing = partial.lines
        guard !existing.isEmpty, !full.lines.isEmpty else { return }
        let shift = lrcShift(full: full.lines, yrc: existing)
        var verbatimCounts: [String: Int] = [:]
        for line in existing {
            let key = dedupeKey(line.text)
            if !key.isEmpty { verbatimCounts[key, default: 0] += 1 }
        }
        var occurrences: [String: Int] = [:]
        var nextNegativeID = -1
        var extra: [LyricLine] = []
        for line in full.lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = dedupeKey(text)
            let occurrence = occurrences[key, default: 0]
            if !key.isEmpty { occurrences[key] = occurrence + 1 }

            if existing.contains(where: { abs($0.time - line.time) < 0.35 }) { continue }
            if existing.contains(where: {
                let realEnd = $0.words?.last?.end ?? $0.end
                return line.time >= $0.time && line.time < min($0.end, realEnd) - 0.1
            }) {
                continue
            }
            if !key.isEmpty, occurrence < (verbatimCounts[key] ?? 0) { continue }
            extra.append(LyricLine(
                id: nextNegativeID,
                time: max(0, line.time - shift),
                end: max(0, line.end - shift),
                text: line.text,
                translation: line.translation,
                romaji: line.romaji,
                furigana: nil,
                words: nil))
            nextNegativeID -= 1
        }
        guard !extra.isEmpty else { return }
        partial.lines = (existing + extra).sorted { $0.time < $1.time }
    }

    private static func dedupeKey(_ text: String) -> String {
        String(text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation })
    }

    private static func lrcShift(full: [LyricLine], yrc: [LyricLine]) -> TimeInterval {
        var deltas: [TimeInterval] = []
        for line in full {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 2 else { continue }
            if let match = yrc.first(where: {
                $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == text
            }) {
                deltas.append(line.time - match.time)
            }
            if deltas.count >= 60 { break }
        }
        guard deltas.count >= 3 else { return 0 }
        deltas.sort()
        let median = deltas[deltas.count / 2]
        guard abs(median) > 0.12, abs(median) < 2.0 else { return 0 }
        return median
    }

    static func lrcText(from lines: [LyricLine]) -> String {
        lines.map { line in
            let minutes = Int(line.time) / 60
            let seconds = line.time - Double(minutes * 60)
            let head = String(format: "[%02d:%05.2f]", minutes, seconds)
            return head + line.text
        }.joined(separator: "\n")
    }

    static func yrcText(from lines: [LyricLine]) -> String {
        lines.compactMap { line -> String? in
            guard let words = line.words, words.count > 1 else { return nil }
            let start = Int((line.time * 1000).rounded())
            let duration = max(0, Int(((line.end - line.time) * 1000).rounded()))
            var body = ""
            for word in words where !word.text.isEmpty {
                let wordStart = Int((word.start * 1000).rounded())
                let wordDuration = max(0, Int(((word.end - word.start) * 1000).rounded()))
                body += "(\(wordStart),\(wordDuration),0)\(word.text)"
            }
            guard !body.isEmpty else { return nil }
            return "[\(start),\(duration)]\(body)"
        }.joined(separator: "\n")
    }

    private static func lrcOffset(in text: String) -> TimeInterval {
        let tag = #/\[offset:\s*([+-]?\d+)\s*\]/#
        guard let match = text.firstMatch(of: tag),
              let milliseconds = Double(match.output.1)
        else { return 0 }
        return milliseconds / 1000
    }

    private static func lineLevelLines(from content: String, isInstrumental: inout Bool) -> [LyricLine] {
        var main = parseLRC(content)

        let offset = lrcOffset(in: content)
        if offset != 0 {
            main = main.map { (time: max(0, $0.time - offset), text: $0.text) }
        }

        // Instrumental marker handling (mirrors YesPlayMusic).
        let instrumentalMarker = "纯音乐，请欣赏"
        if !main.isEmpty, main.count <= 10, main.contains(where: { $0.text.contains(instrumentalMarker) }) {
            isInstrumental = true
            main.removeAll { line in
                line.text.contains(instrumentalMarker)
                    || line.text.range(of: #"^作(词|曲)\s*[:：]"#, options: .regularExpression) != nil
            }
            if main.isEmpty { return [] }
        }
        main.removeAll { $0.text.range(of: #"^作(词|曲)\s*[:：]\s*无$"#, options: .regularExpression) != nil }

        return main.indices.map { index in
            let (time, text) = main[index]
            // A line is sung until the next one starts; the last line, or
            // one before a long break, for six seconds.
            let next = index + 1 < main.count ? main[index + 1].time : .infinity
            let end = min(max(next, time), time + 6)
            return LyricLine(id: index, time: time, end: end, text: text)
        }
    }

    private static func merge(
        _ body: String?,
        into lines: inout [LyricLine],
        keyPath: WritableKeyPath<LyricLine, String?>
    ) {
        guard let body, !body.isEmpty else { return }
        let secondary = parseLRC(body).filter {
            !$0.text.isEmpty && !isPlaceholderSecondary($0.text)
        }
        guard !secondary.isEmpty else { return }
        // A line and a secondary line pair up when each is the other's
        // nearest in time, within 1.5 s. Verbatim (yrc) lines can start a
        // few hundred ms off the lrc grid a translation follows, so the
        // window is wide; the mutual check keeps a secondary line whose
        // own line is missing off a neighbour, and one from serving two.
        func nearest(to time: TimeInterval, in times: [TimeInterval]) -> Int? {
            var best: Int?
            for (index, candidate) in times.enumerated() {
                if let current = best, abs(times[current] - time) <= abs(candidate - time) { continue }
                best = index
            }
            return best
        }
        let lineTimes = lines.map(\.time)
        let secondaryTimes = secondary.map(\.time)
        let lineForSecondary = secondaryTimes.map { nearest(to: $0, in: lineTimes) }
        for (index, time) in lineTimes.enumerated() {
            guard let match = nearest(to: time, in: secondaryTimes),
                  lineForSecondary[match] == index,
                  abs(secondaryTimes[match] - time) < 1.5 else { continue }
            lines[index][keyPath: keyPath] = secondary[match].text
        }
    }

    private static func isPlaceholderSecondary(_ text: String) -> Bool {
        let compact = text.filter { !$0.isWhitespace }
        guard !compact.isEmpty else { return true }
        let filler: Set<Character> = [
            "/", "／", "\\", "-", "—", "–", "－", "…", ".", "·", "*", "_",
        ]
        if compact.allSatisfy({ filler.contains($0) }) { return true }
        return ["暂无翻译", "暂无歌词", "无翻译"].contains(compact.lowercased())
    }

    private static func annotateJapanese(_ lines: inout [LyricLine]) {
        // Readings are only meaningful for Japanese lyrics: fill the romaji
        // gaps the service left, annotate the kanji, and drop stray annotations on
        // everything else. Both are done here rather than in the view so a line
        // is analysed once per track instead of once per frame.
        if RomajiTranscriber.isJapanese(lines.map(\.text)) {
            for i in lines.indices {
                if lines[i].romaji == nil {
                    lines[i].romaji = RomajiTranscriber.transcribe(lines[i].text)
                }
                lines[i].furigana = Furigana.segments(for: lines[i].text)
            }
        } else {
            for i in lines.indices {
                lines[i].romaji = nil
            }
        }
    }

    private static func trimmingTrailingWhitespace(_ text: String) -> String {
        var trimmed = Substring(text)
        while let last = trimmed.last, last.isWhitespace { trimmed.removeLast() }
        return String(trimmed)
    }
}
