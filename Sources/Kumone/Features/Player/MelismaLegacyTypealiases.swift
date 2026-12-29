#if os(iOS)
import MelismaLegacyKit

// 旧版包模块名为 MelismaLegacyKit，内部类型名与新版相同（LyricsView 等）。
// 这里统一加 Legacy 前缀，避免与新版 MelismaKit 的类型混淆。
typealias LegacyLyricsView = MelismaLegacyKit.LyricsView
typealias LegacyLyricsConfiguration = MelismaLegacyKit.LyricsConfiguration
typealias LegacyLyricsColor = MelismaLegacyKit.LyricsColor
typealias LegacyLyricsDocument = MelismaLegacyKit.LyricsDocument
typealias LegacyLyricGroup = MelismaLegacyKit.LyricGroup
typealias LegacyLyricLine = MelismaLegacyKit.LyricLine
typealias LegacyLyricWord = MelismaLegacyKit.LyricWord
typealias LegacyLyricTextLayer = MelismaLegacyKit.LyricTextLayer
typealias LegacyLyricRange = MelismaLegacyKit.LyricRange
typealias LegacyRubySyllable = MelismaLegacyKit.RubySyllable
typealias LegacyTTMLDecoder = MelismaLegacyKit.TTMLDecoder
#endif
