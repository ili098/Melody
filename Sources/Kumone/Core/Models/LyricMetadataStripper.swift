import Foundation

/// 元数据行清理器。
///
/// 规则与实现逐行搬自 SPlayer（`src/utils/lyric/lyricStripper.ts`，
/// 关键词表来自 `src/assets/data/exclude.ts`）：只扫歌词头尾，遇到第一行
/// 真正在唱的词就停手，避免把正文里的「词：」误删。原版把「弱匹配」
/// （带冒号或连字符）也当作扫描可以继续的信号，但不延长剪切点，所以
/// 像 `Self-love he don't love himself` 这样带连字符的正文不会被切掉。
///
/// 唯一和原版不同的地方是最后那道保险：如果一次清理会砍掉一半以上的
/// 行，就整份放弃——宁可留几行「作词：」，也不能把整首歌词吃光。
enum LyricMetadataStripper {
    /// 强匹配关键词。命中后必须是行尾或紧跟分隔符，否则不算。
    private static let keywords: [String] = [
        "作人",
        "版权",
        "贝斯",
        "贝斯Bass",
        "本歌曲商用授权，前往小程序",
        "编曲",
        "编曲 Arranger",
        "编曲Arranged By",
        "编曲Arrangement",
        "策划",
        "策划 Planner",
        "策划统筹",
        "策划统筹Planner and coordinator",
        "出品",
        "出品、发行",
        "出品/发行",
        "出品/发行方",
        "出品/发行公司",
        "出品方Presented by",
        "出品方Presenter",
        "出品公司",
        "出品公司Production Company",
        "出品人",
        "出品人 Publisher",
        "出品人Chief Producer",
        "出品人Presenter",
        "出品人Producer",
        "出品团队",
        "出品团队Production Team",
        "出品Present by",
        "词",
        "词 Lyricist",
        "词曲提供",
        "词曲提供Lyrics & Composition Provided by",
        "词曲提供Lyrics and Composition Provided by",
        "词曲提供Music and Lyrics Provided by",
        "词曲提供Words and Music by",
        "词曲协力",
        "词Lyrics",
        "大提琴",
        "大提琴 Cello",
        "灯光设计",
        "第二小提琴",
        "第二小提琴 Second Violin",
        "第一小提琴",
        "第一小提琴 First Violin",
        "发行",
        "发行方",
        "发行方Publisher",
        "发行公司",
        "发行人",
        "发行Distributed by",
        "发行Distribution",
        "发行Release",
        "发行Released by",
        "翻唱",
        "封面",
        "封面插画Cover illustration",
        "封面设计",
        "封面设计 Cover Design",
        "钢琴/合成器演奏",
        "钢琴演奏",
        "歌名",
        "歌手",
        "工作室",
        "鼓",
        "鼓Drums",
        "合成器演奏",
        "合声",
        "合声编写",
        "和声",
        "和声 Backing Vocals",
        "和声/和声设计",
        "和声编写",
        "和声编写Backing Vocal Arrangement",
        "和声编写Backing Vocals Design",
        "和声演唱",
        "和声Backing Vocal",
        "和音",
        "和音 Bvox",
        "混缩",
        "混音",
        "混音 Mixed by",
        "混音 Mixing Engineer",
        "混音/母带工程师",
        "混音工程师",
        "混音工程师Mixing Engineer",
        "混音师",
        "混音室",
        "混音室Mixing Studio",
        "吉他",
        "吉他 Guitar",
        "吉他Guitars",
        "监制",
        "监制 Deputy Executive Producer",
        "监制Chief Producer",
        "监制Executive Director",
        "监制Supervised production",
        "键盘",
        "乐队统筹",
        "乐器演奏",
        "乐团",
        "联合策划",
        "联合出品",
        "联合出品Co-produced by",
        "联合出品Co-production",
        "联合出品Jointly Produced by",
        "联合出品Published",
        "联合推广",
        "录/混音",
        "录音",
        "录音 Recording Engineer",
        "录音师",
        "录音师Recording Engineer",
        "录音室",
        "录音室 Recording Studio",
        "录音制作",
        "鸣谢",
        "母带",
        "母带 Mastered by",
        "母带处理工程师",
        "母带工程师",
        "母带工程师Mastering Engineer",
        "母带后期处理工程师",
        "母带后期处理工程师Mastering Engineer",
        "母带后期处理录音室",
        "母带后期处理录音室Mastering Studio",
        "母带后期制作人",
        "母带后期制作人Mastering Producer",
        "配唱制作人",
        "配唱制作人 Vocals Producer",
        "配唱制作人Vocal Producer",
        "企划",
        "企划宣传",
        "企划宣传Propaganda",
        "企划营销",
        "企划制作A&R Planning",
        "企划Planning",
        "曲",
        "曲 Composer",
        "设计",
        "设计Design",
        "特别鸣谢",
        "特别鸣谢/艺人支持",
        "特别鸣谢Acknowledgement",
        "特别企划",
        "题记",
        "统筹",
        "统筹Coordinator",
        "统筹Planning",
        "推广",
        "推广策划",
        "推广策划Marketing Strategy",
        "推广策划Promotion Planning",
        "推广策划Promotion Strategy",
        "推广统筹 Promotion Coordinator",
        "推广宣传",
        "推广营销 Marketing Promotion",
        "维伴音乐",
        "文案",
        "文案Copywriting",
        "弦乐",
        "弦乐 Strings",
        "弦乐编写",
        "弦乐编写Strings Arrangement",
        "弦乐监制",
        "弦乐录音师",
        "弦乐录音室",
        "项目统筹",
        "项目统筹 Project Coordinator",
        "宣传",
        "宣传/推广",
        "宣推",
        "演唱",
        "艺术指导",
        "艺术指导Art Director",
        "音乐项目总监Project Executive",
        "音乐制作",
        "音乐制作发行",
        "音乐制作Music Production",
        "音频编辑",
        "营销推广",
        "营销推广/出品/发行",
        "营销推广Marketing",
        "营销推广Marketing Promotion",
        "原唱",
        "制作发行",
        "制作公司",
        "制作公司 Production",
        "制作公司/OP",
        "制作公司Produce Company",
        "制作人",
        "制作人 Producer",
        "制作人Music Producer",
        "制作人Record Producer",
        "制作统筹",
        "制作统筹Executive Producer",
        "制作团队",
        "制作助理",
        "中提琴",
        "中提琴 Viola",
        "专辑",
        "总策划",
        "总策划 Chief Planner",
        "总策划Chref Planner",
        "总监制 Chief Executive Producer",
        "总企划",
        "作词",
        "作曲",
        "Acknowledgement",
        "Additional Vocal by",
        "Arranged By",
        "Arrangement",
        "Arranger",
        "Art Director",
        "Artist",
        "Background Vocals by",
        "Backing Vocal",
        "Backing Vocal Arrangement",
        "Backing Vocals",
        "Backing Vocals Design",
        "Bass",
        "Cello",
        "Chief Producer",
        "Chref Planner",
        "Co-produced by",
        "Co-Producer",
        "Co-production",
        "Composed by",
        "Composer",
        "Copywriting",
        "Cover Design",
        "Design",
        "Distributed by",
        "Distribution",
        "Drums",
        "Executive Producer",
        "First Violin",
        "Guitar",
        "Guitars",
        "Jointly Produced by",
        "Lyricist",
        "Lyrics",
        "Lyrics & Composition Provided by",
        "Lyrics and Composition Provided by",
        "Lyrics by",
        "Marketing Promotion",
        "Marketing Strategy",
        "Mastered by",
        "Mastering Engineer",
        "Mixing Engineer",
        "Music and Lyrics Provided by",
        "Music Production",
        "OP",
        "OP、SP",
        "OP/发行",
        "OP/SP",
        "Planner",
        "Planner and coordinator",
        "Presented by",
        "Presenter",
        "Produce Company",
        "Produced by",
        "Producer",
        "Production Company",
        "Production Team",
        "Promotion Planning",
        "Promotion Strategy",
        "Propaganda",
        "Published by",
        "Publisher",
        "Record Producer",
        "Recorded at",
        "Recording Engineer",
        "Recording Studio",
        "Release",
        "Released by",
        "Repertoire Owner",
        "Second Violin",
        "Songs Title",
        "SP",
        "Strings",
        "Strings Arrangement",
        "Supervised production",
        "Viola",
        "Vocal Engineer",
        "Vocal Producer",
        "Vocals by",
        "Vocals Produced by",
        "Words and Music by",
        "Written by"
    ]

    /// 强匹配正则。
    private static let regexes: [NSRegularExpression] = [
        #"(?:【.*?音乐人.*?】|\(.*?音乐人.*?\)|「.*?音乐人.*?」|（.*?音乐人.*?）|『.*?音乐人.*?』)"#,
        #".*?未经.*?不得.*?"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static let separators: Set<Character> = [
        ":", "：", ",", "，", ".", "。", "!", "！", "-", "_",
        "(", "（", "[", "【", "{", "『", "「",
    ]

    private static let bracketPairs: [(Character, Character)] = [
        ("(", ")"), ("（", "）"), ("【", "】"), ("[", "]"),
        ("{", "}"), ("『", "』"), ("「", "」"),
    ]

    private struct ScanLimit { let ratio: Double; let minLines: Int; let maxLines: Int }
    private static let headerLimit = ScanLimit(ratio: 0.2, minLines: 20, maxLines: 70)
    private static let footerLimit = ScanLimit(ratio: 0.2, minLines: 20, maxLines: 50)

    /// 清掉头尾的元数据行。`title` / `artists` 用来识别第一行的
    /// 「歌名 - 歌手」以及「歌手：」这种分段标题。
    static func strip(_ lines: [LyricLine], title: String? = nil, artists: [String] = []) -> [LyricLine] {
        let total = lines.count
        guard total > 1 else { return lines }

        var startIndex = 0
        if let title, !title.isEmpty, !artists.isEmpty,
           let first = lines.first.map({ $0.text }), !first.isEmpty {
            let lower = first.lowercased()
            if lower.contains(title.lowercased()),
               artists.contains(where: { !$0.isEmpty && lower.contains($0.lowercased()) }) {
                startIndex = 1
            }
        }

        let head = limit(headerLimit, total)
        let start = headerCutoff(lines, from: startIndex, limit: head, artists: artists)
        let foot = limit(footerLimit, total)
        let end = footerCutoff(lines, from: start, limit: foot, artists: artists)

        guard start != 0 || end != total else { return lines }
        // 保险：正文被砍掉一半以上，一定是规则吃到了歌词本身。
        if total > 8, end - start < total / 2 { return lines }
        return Array(lines[start..<end])
    }

    private static func limit(_ config: ScanLimit, _ total: Int) -> Int {
        let proportional = Int(ceil(Double(total) * config.ratio))
        return min(min(max(proportional, config.minLines), config.maxLines), total)
    }

    /// 从头往下扫，返回正文第一行的下标。
    private static func headerCutoff(_ lines: [LyricLine], from start: Int,
                                     limit: Int, artists: [String]) -> Int {
        var lastMetadata = start - 1
        let end = max(start, limit)
        var index = start
        while index < end, index < lines.count {
            let text = lines[index].text
            if text.isEmpty { index += 1; continue }
            let strict = isStrict(text, artists: artists)
            let weak = looksLikeMetadata(text)
            if !strict && !weak { break }
            if strict { lastMetadata = index }
            index += 1
        }
        return lastMetadata + 1
    }

    /// 从尾往上扫，返回正文结束的下标（不含）。
    private static func footerCutoff(_ lines: [LyricLine], from start: Int,
                                     limit: Int, artists: [String]) -> Int {
        guard start < lines.count else { return start }
        let scanEnd = max(start, lines.count - limit)
        var firstMetadata = lines.count
        var index = lines.count - 1
        while index >= scanEnd {
            let text = lines[index].text
            if text.isEmpty { index -= 1; continue }
            let strict = isStrict(text, artists: artists)
            let weak = looksLikeMetadata(text)
            if !strict && !weak { break }
            if strict { firstMetadata = index }
            index -= 1
        }
        return firstMetadata
    }

    /// 强匹配：关键词 + 分隔符，或命中正则。
    private static func isStrict(_ text: String, artists: [String]) -> Bool {
        let cleaned = clean(text)
        let normalized = cleaned.lowercased().filter { !$0.isWhitespace }

        if !artists.isEmpty {
            // 「Coi Leray：」「Metro Boomin / Coi Leray：」这种分段标题，
            // 单独一行只有歌手名加冒号，没有关键词可匹配。
            var withoutSeparator = normalized
            if withoutSeparator.hasSuffix(":") || withoutSeparator.hasSuffix("：") {
                withoutSeparator.removeLast()
            }
            if withoutSeparator != normalized || withoutSeparator.isEmpty {
                let names = artists
                    .map { $0.lowercased().filter { !$0.isWhitespace } }
                    .filter { !$0.isEmpty }
                let parts = withoutSeparator
                    .split(whereSeparator: { $0 == "/" || $0 == "&" || $0 == "、" || $0 == "," })
                    .map(String.init)
                if !parts.isEmpty, parts.allSatisfy({ part in names.contains(where: { $0 == part }) }) {
                    return true
                }
            }
        }

        for keyword in keywords {
            let key = keyword.lowercased().filter { !$0.isWhitespace }
            guard !key.isEmpty, normalized.hasPrefix(key) else { continue }
            let remainder = normalized.dropFirst(key.count)
            if remainder.isEmpty { return true }
            if let first = remainder.first, separators.contains(first) { return true }
        }

        let range = NSRange(text.startIndex..., in: text)
        return regexes.contains { $0.firstMatch(in: text, options: [], range: range) != nil }
    }

    /// 弱匹配：带冒号或连字符的行。它能让扫描继续，但不延长剪切点。
    private static func looksLikeMetadata(_ text: String) -> Bool {
        let cleaned = clean(text)
        return cleaned.contains(":") || cleaned.contains("：") || cleaned.contains("-")
    }

    /// 去掉行首尾的括号：`(作曲: 周杰伦)` → `作曲: 周杰伦`；
    /// `(Live) 作曲：周杰伦` → `作曲：周杰伦`。
    private static func clean(_ text: String) -> String {
        var processed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        var rounds = 0
        while changed && rounds < 5 {
            changed = false
            rounds += 1
            for (open, close) in bracketPairs {
                guard processed.first == open else { continue }
                if processed.last == close, processed.count > 2 {
                    processed = String(processed.dropFirst().dropLast())
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                    break
                }
                if let closeIndex = processed.firstIndex(of: close) {
                    let after = String(processed[processed.index(after: closeIndex)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !after.isEmpty {
                        processed = after
                        changed = true
                        break
                    }
                }
            }
        }
        return processed
    }
}
