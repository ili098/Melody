import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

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
    /// Per-word timings for karaoke highlighting — measured for a `yrc`
    /// line, spread across the characters for an `lrc` one — whose text
    /// joined is exactly `text`, so the wipe maps one opacity to one
    /// character. Nil when the line has nothing to sing (no letters).
    var words: [LyricWord]?
}

struct ParsedLyrics: Hashable {
    var lines: [LyricLine] = []
    var isInstrumental = false
    var contributor: String?
    var translationContributor: String?

    var isEmpty: Bool { lines.isEmpty }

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

/// 歌词原始的逐字格式。`yrc` 来自网易云，`qrc` 来自 QQ 音乐，`krc` 来自
/// 酷狗；三者都能给出每个字的时间，`lrc` 只有整行时间。
enum LyricTextFormat: String, Codable, CaseIterable {
    case ttml
    case yrc
    case qrc
    case krc
    case lrc

    var isVerbatim: Bool { self != .lrc }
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
            let text = words.map(\.text).joined()
            guard !text.isEmpty else { continue }
            let end = lineDuration > 0 ? lineStart + lineDuration : (words.last?.end ?? lineStart)
            lines.append(LyricLine(id: lines.count, time: lineStart, end: end, text: text, words: words))
        }
        return lines
    }

    /// QQ 音乐的 QRC：行首 `[start,dur]`，行内 `(start,dur[,?])字`，时间轴是
    /// 全曲绝对毫秒。云端返回的是包在 XML 里的转义文本，先剥壳再按字切。
    static func parseQRC(_ qrc: String) -> [LyricLine] {
        parseTimedWords(strippingQRCWrapper(qrc), relative: false)
    }

    /// 酷狗的 KRC：行首 `[start,dur]`，行内 `<offset,dur,0>字`，offset 相对
    /// 本行起点。
    static func parseKRC(_ krc: String) -> [LyricLine] {
        parseTimedWords(krc, relative: true)
    }

    /// AMLL TTML：`<p begin end>` 是一行，里面带 `begin/end` 的 `<span>` 是字。
    /// `ttm:role="x-translation"` 的 span 是翻译，`x-bg` 是和声，都不进主歌词。
    static func parseTTML(_ xml: String) -> [LyricLine] {
        guard let data = xml.data(using: .utf8) else { return [] }
        let delegate = TTMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return delegate.finish() }
        return delegate.finish()
    }

    /// Shared parser for the two 逐字 formats. Everything before the first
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
            for match in content.matches(of: tuple) {
                let text = String(content[segmentStart..<match.range.lowerBound])
                if let last = words.indices.last, !text.isEmpty {
                    words[last] = words[last].replacingText(words[last].text + text)
                }
                let rawStart = (Double(match.output.1) ?? 0) / 1000
                let duration = (Double(match.output.2) ?? 0) / 1000
                words.append(LyricWord(
                    text: "",
                    start: relative ? lineStart + rawStart : rawStart,
                    duration: duration))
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
            let text = words.map(\.text).joined()
            guard !text.isEmpty else { continue }
            let end = lineDuration > 0 ? lineStart + lineDuration : (words.last?.end ?? lineStart)
            lines.append(LyricLine(id: lines.count, time: lineStart, end: end, text: text, words: words))
        }
        return lines
    }

    /// QRC 的云端文本是 `<QrcInfos><Lyric_1 LyricContent="…"/>`，属性里再套一层
    /// HTML 实体。取出内容并还原换行，否则一个 `[0,2250]` 都匹配不到。
    private static func strippingQRCWrapper(_ body: String) -> String {
        guard let marker = body.range(of: "LyricContent=\"") else { return body }
        let rest = body[marker.upperBound...]
        let content = rest.range(of: "\"").map { String(rest[..<$0.lowerBound]) } ?? String(rest)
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

    /// 把任意来源的歌词解析成统一的 `ParsedLyrics`，并合入翻译 / 罗马音。
    static func parse(
        format: LyricTextFormat,
        content: String,
        translation: String? = nil,
        romaji: String? = nil
    ) -> ParsedLyrics {
        var out = ParsedLyrics()
        var lines: [LyricLine]
        switch format {
        case .yrc:
            lines = parseYRC(content)
        case .qrc:
            lines = parseQRC(content)
        case .krc:
            lines = parseKRC(content)
        case .ttml:
            lines = parseTTML(content)
        case .lrc:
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
        var out = yrc.isEmpty
            ? parse(format: .lrc, content: lrc, translation: translation, romaji: romaji)
            : parse(format: .yrc, content: yrc, translation: translation, romaji: romaji)
        if out.lines.isEmpty, !lrc.isEmpty {
            out = parse(format: .lrc, content: lrc, translation: translation, romaji: romaji)
        }
        out.contributor = response.lyricUser?.nickname
        out.translationContributor = response.transUser?.nickname
        return out
    }

    /// 把歌词行还原成标准 LRC，供 AutoMix 的歌词时序和离线缓存使用。
    static func lrcText(from lines: [LyricLine]) -> String {
        lines.map { line in
            let minutes = Int(line.time) / 60
            let seconds = line.time - Double(minutes * 60)
            let head = String(format: "[%02d:%05.2f]", minutes, seconds)
            return head + line.text
        }.joined(separator: "\n")
    }

    private static func lineLevelLines(from content: String, isInstrumental: inout Bool) -> [LyricLine] {
        var main = parseLRC(content)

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

    /// QQ 音乐在没有翻译的行上会返回 `//`、`—` 这类占位符，网易云偶尔也会给
    /// `//`。它们不是歌词，直接丢掉，免得歌词下面多出一行斜杠。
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

/// TTML 的 XML 解析。只关心 `<p>` / `<span>` 的时间与文字，其余元数据忽略。
private final class TTMLDelegate: NSObject, XMLParserDelegate {
    private enum SpanKind {
        case word
        case translation
        case background
    }

    private struct Span {
        let kind: SpanKind
        let start: TimeInterval?
        let end: TimeInterval?
        var text: String
    }

    private var spans: [Span] = []
    private var lines: [LyricLine] = []
    private var lineStart: TimeInterval?
    private var lineEnd: TimeInterval?
    private var lineText = ""
    private var lineWords: [LyricWord] = []
    private var translation = ""
    private var paragraphDepth = 0
    private var skippingParagraph = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName.lowercased() {
        case "p":
            paragraphDepth += 1
            guard paragraphDepth == 1 else { return }
            lineStart = Self.time(attributeDict["begin"])
            lineEnd = Self.time(attributeDict["end"])
            let role = attributeDict["ttm:role"] ?? attributeDict["role"] ?? ""
            skippingParagraph = role.contains("translation") || role.contains("x-bg")
            lineText = ""
            lineWords = []
            translation = ""
            spans = []
        case "span":
            guard paragraphDepth > 0 else { return }
            let role = attributeDict["ttm:role"] ?? attributeDict["role"] ?? ""
            let kind: SpanKind
            if role.contains("translation") {
                kind = .translation
            } else if role.contains("x-bg") {
                kind = .background
            } else {
                kind = .word
            }
            spans.append(Span(
                kind: kind,
                start: Self.time(attributeDict["begin"]),
                end: Self.time(attributeDict["end"]),
                text: ""))
        case "br":
            if paragraphDepth > 0 { lineText += "\n" }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard paragraphDepth > 0 else { return }
        if var last = spans.popLast() {
            last.text += string
            spans.append(last)
        } else {
            lineText += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName.lowercased() == "span" {
            guard let span = spans.popLast() else { return }
            switch span.kind {
            case .translation:
                translation += span.text
            case .background:
                break
            case .word:
                guard let start = span.start else {
                    lineText += span.text
                    return
                }
                let text = span.text
                guard !text.isEmpty else { return }
                // 英文歌词的字间空格经常单独成一个 span，丢掉就会粘成
                // "Helloworld"；空格并到前一个字上，行首行尾再统一裁掉。
                if text.allSatisfy(\.isWhitespace) {
                    if let last = lineWords.indices.last {
                        lineWords[last] = lineWords[last].replacingText(lineWords[last].text + text)
                    } else {
                        lineText += text
                    }
                    return
                }
                let end = max(span.end ?? start, start)
                lineWords.append(LyricWord(text: text, start: start, duration: end - start))
            }
            return
        }

        guard elementName.lowercased() == "p", paragraphDepth > 0 else { return }
        paragraphDepth -= 1
        guard paragraphDepth == 0 else { return }
        if skippingParagraph {
            skippingParagraph = false
            return
        }

        var words = lineWords
        if words.isEmpty {
            let text = lineText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let start = lineStart ?? 0
            let end = lineEnd ?? start + 6
            lines.append(LyricLine(
                id: lines.count,
                time: start,
                end: max(end, start),
                text: text,
                translation: translation.isEmpty ? nil : translation))
            return
        }
        if let first = words.indices.first {
            words[first] = words[first].replacingText(
                String(words[first].text.drop(while: \.isWhitespace)))
        }
        if let last = words.indices.last {
            var trimmed = Substring(words[last].text)
            while let character = trimmed.last, character.isWhitespace { trimmed.removeLast() }
            words[last] = words[last].replacingText(String(trimmed))
        }
        words.removeAll { $0.text.isEmpty }
        let text = words.map(\.text).joined()
        guard !text.isEmpty else { return }
        let start = lineStart ?? words.first?.start ?? 0
        let end = lineEnd ?? words.last?.end ?? start + 6
        lines.append(LyricLine(
            id: lines.count,
            time: start,
            end: max(end, start),
            text: text,
            translation: translation.isEmpty ? nil : translation,
            words: words))
    }

    func finish() -> [LyricLine] {
        guard !lines.isEmpty else { return [] }
        var result = lines
        for index in result.indices {
            if result[index].end <= result[index].time {
                let next = index + 1 < result.count ? result[index + 1].time : result[index].time + 6
                let end = min(max(next, result[index].time), result[index].time + 6)
                let line = result[index]
                result[index] = LyricLine(
                    id: line.id,
                    time: line.time,
                    end: end,
                    text: line.text,
                    translation: line.translation,
                    romaji: line.romaji,
                    furigana: line.furigana,
                    words: line.words)
            }
        }
        return result
    }

    private static func time(_ raw: String?) -> TimeInterval? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        text = text.replacingOccurrences(of: ",", with: ".")
        let parts = text.split(separator: ":")
        let values = parts.compactMap { Double($0) }
        guard values.count == parts.count else { return nil }
        switch values.count {
        case 3: return values[0] * 3600 + values[1] * 60 + values[2]
        case 2: return values[0] * 60 + values[1]
        case 1: return values[0]
        default: return nil
        }
    }
}
