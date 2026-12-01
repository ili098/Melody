import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Kumone → AMLL 歌词数据转换

/// 将 Kumone 的 `ParsedLyrics` 转换为参考项目 well-music 的 `LyricLineData` 格式。
///
/// 参考项目格式（时间单位均为**秒**，AMLL HTML 内部 Hu() 函数自动转毫秒）：
/// ```
/// {
///   "time": 0.0,
///   "end": 5.0,
///   "lrc": "你好",
///   "index": 0,
///   "words": [
///     { "text": "你", "start": 0.0, "end": 0.3 },
///     { "text": "好", "start": 0.3, "end": 0.8 }
///   ],
///   "translatedLyric": "Hello"
/// }
/// ```
enum AMLLDataConverter {

    /// 转换完整歌词。
    static func convert(_ parsed: ParsedLyrics) -> [[String: Any]] {
        // 先过滤歌词中的元数据行（作词/作曲/编曲/制作人等），移植自 SPlayer 的 stripLyricMetadata 机制
        let filteredLines = AMLLLyricMetadataFilter.filter(parsed.lines)
        guard !filteredLines.isEmpty else { return [] }

        var result: [[String: Any]] = []
        for (index, line) in filteredLines.enumerated() {
            // 行结束时间：下一行的起始时间，或最后一个字的结束时间
            let lineEnd: TimeInterval
            if index + 1 < filteredLines.count {
                lineEnd = filteredLines[index + 1].time
            } else if let words = line.words, let last = words.last {
                lineEnd = last.end
            } else {
                lineEnd = line.time + 5.0 // 兜底 5 秒
            }

            let words = convertWords(line: line, lineEnd: lineEnd)

            var dict: [String: Any] = [
                "time": line.time,
                "end": lineEnd,
                "lrc": line.text,
                "index": index,
                "words": words,
            ]
            if let translation = line.translation, !translation.isEmpty {
                dict["translatedLyric"] = translation
            }
            result.append(dict)
        }
        return result
    }

    /// 转换逐字数据。如果没有逐字数据，则用整行文本构造一个 word。
    private static func convertWords(line: LyricLine, lineEnd: TimeInterval) -> [[String: Any]] {
        if let words = line.words, !words.isEmpty {
            return words.map { word in
                [
                    "text": word.text,
                    "start": word.start,
                    "end": word.end,
                ]
            }
        }
        // 无逐字数据：整行作为一个 word
        return [
            [
                "text": line.text,
                "start": line.time,
                "end": lineEnd,
            ]
        ]
    }
}

// MARK: - AMLL 歌词元数据过滤器（移植自 SPlayer stripLyricMetadata）

/// 过滤歌词开头和结尾的元数据行（作词/作曲/编曲/制作人/混音/母带等）。
///
/// 算法移植自 SPlayer（imsyy/SPlayer）的 `lyricStripper.ts`：
/// - 扫描歌词头部（前 20%，最少 20 行最多 70 行）和尾部（后 20%，最少 20 行最多 50 行）
/// - 强匹配：行首匹配关键词 + 分隔符（: ：, ，. 。! ！- _ ( （[ 【{ 『 「）
/// - 弱匹配：行中包含 : ：或 -，夹在强匹配行之间时视为元数据
/// - 遇到既不强匹配也不弱匹配的行即停止扫描（防火墙，避免误删歌词正文）
enum AMLLLyricMetadataFilter {

    /// 元数据关键词列表（不含冒号），移植自 SPlayer exclude.ts，覆盖常见中英文制作信息
    static let keywords: [String] = [
        // 中文核心
        "作词", "作曲", "编曲", "制作人", "监制", "策划", "统筹", "出品", "发行",
        "混音", "母带", "录音", "和声", "合声", "和音", "吉他", "贝斯", "鼓",
        "钢琴", "键盘", "弦乐", "大提琴", "中提琴", "小提琴", "合成器",
        "文案", "设计", "封面", "推广", "宣传", "营销", "鸣谢", "特别鸣谢",
        "原唱", "翻唱", "演唱", "歌手", "歌名", "专辑", "工作室", "乐团",
        "词", "曲", "OP", "SP",
        // 中文扩展
        "配唱制作人", "音乐制作", "制作发行", "制作公司", "制作团队", "制作统筹", "制作助理",
        "混音工程师", "混音师", "混音室", "录音师", "录音室", "录音制作",
        "母带工程师", "母带处理", "母带后期", "母带后期处理工程师", "母带后期制作人",
        "和声编写", "和声演唱", "和声设计", "合声编写", "弦乐编写", "弦乐监制",
        "弦乐录音师", "弦乐录音室", "吉他演奏", "贝斯演奏", "钢琴演奏",
        "钢琴/合成器演奏", "合成器演奏", "乐器演奏", "乐队统筹",
        "出品人", "出品方", "出品公司", "出品团队", "出品/发行", "出品、发行",
        "发行人", "发行方", "发行公司", "联合出品", "联合策划", "联合推广",
        "总策划", "总企划", "总监制", "项目统筹", "企划", "企划宣传", "企划营销",
        "推广策划", "推广统筹", "宣推", "营销推广", "艺术指导", "音乐项目总监",
        "灯光设计", "封面设计", "封面插画", "题记", "词曲提供", "词曲协力",
        "录/混音", "混音/母带工程师", "音频编辑", "维伴音乐",
        "本歌曲商用授权", "未经", "不得",
        // 英文核心
        "Lyrics", "Lyricist", "Lyrics by", "Composed by", "Composer",
        "Arranged by", "Arrangement", "Arranger", "Producer", "Produced by",
        "Music Production", "Mixing Engineer", "Mixed by", "Mastered by",
        "Mastering Engineer", "Recording Engineer", "Recording Studio",
        "Backing Vocals", "Background Vocals by", "Backing Vocal",
        "Guitar", "Guitars", "Bass", "Drums", "Strings", "Strings Arrangement",
        "Cello", "Viola", "First Violin", "Second Violin",
        "Publisher", "Presented by", "Presenter", "Production Company",
        "Production Team", "Distributed by", "Distribution", "Release", "Released by",
        "Co-produced by", "Co-Producer", "Co-production", "Jointly Produced by",
        "Executive Producer", "Chief Producer", "Planner", "Coordinator",
        "Design", "Cover Design", "Copywriting", "Marketing", "Promotion",
        "Acknowledgement", "Record Producer", "Vocal Producer", "Vocals by",
        "Vocals Produced by", "Words and Music by", "Written by",
        "Lyrics and Composition Provided by", "Music and Lyrics Provided by",
        "Additional Vocal by", "Art Director", "Recorded at",
        "Repertoire Owner", "Songs Title", "Artist",
        "OP", "SP", "Produce Company",
    ]

    /// 强匹配分隔符（关键词后紧跟的字符）
    private static let separators: Set<Character> = [
        ":", "：", ",", "，", ".", "。", "!", "！", "-", "_",
        "(", "（", "[", "【", "{", "『", "「",
    ]

    /// 主入口：过滤歌词行数组中的元数据行
    static func filter(_ lines: [LyricLine]) -> [LyricLine] {
        guard !lines.isEmpty else { return [] }
        let total = lines.count

        // 头部扫描范围：20%，最少 20 行，最多 70 行
        let headerLimit = min(max(Int(ceil(Double(total) * 0.2)), 20), min(70, total))
        // 尾部扫描范围：20%，最少 20 行，最多 50 行
        let footerLimit = min(max(Int(ceil(Double(total) * 0.2)), 20), min(50, total))

        let startIdx = findHeaderCutoff(lines: lines, limit: headerLimit)
        let endIdx = findFooterCutoff(lines: lines, startIndex: startIdx, limit: footerLimit)

        if startIdx == 0 && endIdx == total {
            return lines
        }
        return Array(lines[startIdx..<endIdx])
    }

    // MARK: - 头部扫描

    /// 从头部扫描，返回正文开始的索引
    private static func findHeaderCutoff(lines: [LyricLine], limit: Int) -> Int {
        var lastMetadataIndex = -1
        for i in 0..<min(limit, lines.count) {
            let text = lines[i].text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }

            let strict = isStrictMatch(text)
            let weak = looksLikeMetadata(text)

            // 遇到既不强匹配也不弱匹配的行，停止扫描（防火墙）
            if !strict && !weak {
                break
            }
            if strict {
                lastMetadataIndex = i
            }
        }
        return lastMetadataIndex + 1
    }

    // MARK: - 尾部扫描

    /// 从尾部扫描，返回正文结束的索引（不包含）
    private static func findFooterCutoff(lines: [LyricLine], startIndex: Int, limit: Int) -> Int {
        guard startIndex < lines.count else { return lines.count }
        let scanEnd = max(startIndex, lines.count - limit)
        var firstFooterIndex = lines.count

        for i in stride(from: lines.count - 1, through: scanEnd, by: -1) {
            let text = lines[i].text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }

            let strict = isStrictMatch(text)
            let weak = looksLikeMetadata(text)

            if !strict && !weak {
                break
            }
            if strict {
                firstFooterIndex = i
            }
        }
        return firstFooterIndex
    }

    // MARK: - 匹配逻辑

    /// 强匹配：清理括号后，行首匹配关键词 + 分隔符
    private static func isStrictMatch(_ text: String) -> Bool {
        let cleaned = cleanTextForCheck(text)
        // 转小写并移除空格进行匹配
        let normalized = cleaned.lowercased().replacingOccurrences(of: " ", with: "")

        for kw in keywords {
            let normalizedKw = kw.lowercased().replacingOccurrences(of: " ", with: "")
            guard normalized.hasPrefix(normalizedKw) else { continue }
            let remainder = String(normalized.dropFirst(normalizedKw.count))
            // 完全匹配关键词（如单独一行 "OP"）
            if remainder.isEmpty {
                return true
            }
            // 关键词后紧跟分隔符
            if let firstChar = remainder.first, separators.contains(firstChar) {
                return true
            }
        }
        return false
    }

    /// 弱匹配：行中包含 : ：或 -（可能是元数据但无对应关键词）
    private static func looksLikeMetadata(_ text: String) -> Bool {
        let cleaned = cleanTextForCheck(text)
        return cleaned.contains(":") || cleaned.contains("：") || cleaned.contains("-")
    }

    /// 清理行首尾的括号，如 (作曲：xxx) -> 作曲：xxx
    private static func cleanTextForCheck(_ text: String) -> String {
        var processed = text.trimmingCharacters(in: .whitespaces)
        let brackets: [(open: String, close: String)] = [
            ("(", ")"), ("（", "）"), ("【", "】"), ("[", "]"),
            ("{", "}"), ("『", "』"), ("「", "」"),
        ]

        var changed = true
        var loopCount = 0
        while changed && loopCount < 5 {
            changed = false
            loopCount += 1
            for (open, close) in brackets {
                if processed.hasPrefix(open) {
                    // 完全包裹：(作曲：周杰伦)
                    if processed.hasSuffix(close) {
                        processed = String(processed.dropFirst(open.count).dropLast(close.count))
                            .trimmingCharacters(in: .whitespaces)
                        changed = true
                        break
                    }
                    // 前缀括号：(Live) 作曲：周杰伦
                    if let closeIdx = processed.firstIndex(of: Character(close)) {
                        let after = processed[processed.index(after: closeIdx)...]
                            .trimmingCharacters(in: .whitespaces)
                        if !after.isEmpty {
                            processed = after
                            changed = true
                            break
                        }
                    }
                }
            }
        }
        return processed
    }
}

extension PlatformImage {

    /// 转为 JPEG base64 data URL，供 WKWebView 中的 AMLL WebGL 渲染使用。
    /// data URL 不存在跨域问题，可直接用于 WebGL 纹理。
    func amllJPEGDataURL(compressionQuality: CGFloat = 0.85) -> String? {
        #if os(iOS)
        guard let data = jpegData(compressionQuality: compressionQuality) else { return nil }
        #elseif os(macOS)
        guard let tiff = tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
        else { return nil }
        #endif
        let base64 = data.base64EncodedString(options: [])
        return "data:image/jpeg;base64,\(base64)"
    }
}
