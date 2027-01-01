import XCTest
import MelismaKit
import MelismaKitBenchCore

///
/// `Fixtures/MelismaKitBenchCore.SyntheticTTML`
final class SyntheticCorpusTests: XCTestCase {

    private func decode(_ file: SyntheticTTML.CorpusFile) throws -> LyricsDocument {
        try TTMLDecoder().decode(Data(SyntheticTTML.corpus(file).utf8))
    }


    func testGeneratorIsDeterministic() {
        for file in SyntheticTTML.CorpusFile.allCases {
            XCTAssertEqual(SyntheticTTML.corpus(file), SyntheticTTML.corpus(file), "\(file.fileName) 必须确定性生成")
        }
        for mode in SyntheticTTML.ScaleMode.allCases {
            XCTAssertEqual(
                SyntheticTTML.scaled(lines: 120, mode: mode),
                SyntheticTTML.scaled(lines: 120, mode: mode),
                "scale=120 mode=\(mode.rawValue) 必须确定性生成"
            )
        }
    }


    func testAllCorpusFilesDecode() throws {
        for file in SyntheticTTML.CorpusFile.allCases {
            let doc = try decode(file)
            XCTAssertGreaterThan(doc.groups.count, 0, "\(file.fileName) 至少 1 组")
            for group in doc.groups {
                XCTAssertTrue(group.main.range.end?.isFinite == true, "\(file.fileName) 主行范围必须有界")
                XCTAssertFalse(group.main.text.isEmpty, "\(file.fileName) 主行文本非空")
            }
        }
    }


    func testWordTimedCorpus() throws {
        let doc = try decode(.wordTimed)
        XCTAssertTrue(doc.groups.allSatisfy { $0.main.isWordTimed })
        XCTAssertGreaterThan(doc.groups[0].main.words.count, 1)
    }

    func testLineTimedCorpus() throws {
        let doc = try decode(.lineTimed)
        XCTAssertTrue(doc.groups.allSatisfy { !$0.main.isWordTimed })
    }

    func testRubyCorpus() throws {
        let doc = try decode(.ruby)
        XCTAssertTrue(doc.groups.contains { group in
            group.main.words.contains { !$0.ruby.isEmpty }
        })
    }

    func testDuetCorpus() throws {
        let doc = try decode(.duet)
        let agents = Set(doc.groups.map(\.main.agent))
        XCTAssertGreaterThanOrEqual(agents.count, 2)
        XCTAssertTrue(doc.groups.contains { $0.main.isDuet })
    }

    func testTranslationCorpus() throws {
        let doc = try decode(.translation)
        XCTAssertTrue(doc.groups.contains { group in
            group.main.translations.contains { !$0.text.isEmpty }
        })
    }

    func testRomanizationCorpus() throws {
        let doc = try decode(.romanization)
        XCTAssertTrue(doc.groups.contains { group in
            group.main.romanizations.contains { !$0.text.isEmpty }
        })
    }

    func testBackgroundCorpus() throws {
        let doc = try decode(.background)
        let backgrounds = doc.groups.compactMap(\.background).filter { !$0.words.isEmpty }
        XCTAssertFalse(backgrounds.isEmpty)
        for bg in backgrounds {
            XCTAssertFalse(bg.words[0].text.hasPrefix("("))
            XCTAssertFalse(bg.words[bg.words.count - 1].text.hasSuffix(")"))
        }
    }

    func testInterludeCorpus() throws {
        let doc = try decode(.interlude)
        var maxGap = 0.0
        for i in 1..<doc.groups.count {
            let gap = doc.groups[i].main.range.start - (doc.groups[i - 1].main.range.end ?? doc.groups[i - 1].main.range.start)
            maxGap = max(maxGap, gap)
        }
        XCTAssertGreaterThanOrEqual(maxGap, 4.0)
    }

    func testLongWordsCorpus() throws {
        let doc = try decode(.longWords)
        XCTAssertTrue(doc.groups.contains { group in
            group.main.words.contains { $0.text.count > 40 }
        })
    }

    func testCJKEmojiRTLCombiningCorpus() throws {
        let doc = try decode(.cjkEmojiRTLCombining)
        let text = doc.groups.flatMap { $0.main.words.map(\.text) }.joined()
        XCTAssertTrue(text.contains("城市"))
        XCTAssertTrue(text.contains("🌃"))
        XCTAssertTrue(text.contains("أنوار"))
        XCTAssertTrue(text.contains("cafe\u{301}"))
        // ZWJ emoji grapheme cluster
        XCTAssertTrue(text.contains("👩\u{200D}👩\u{200D}👧\u{200D}👦"))
    }

    func testMultilingualCorpus() throws {
        let doc = try decode(.multilingual)
        XCTAssertEqual(doc.groups.count, 6)
        XCTAssertTrue(doc.groups.allSatisfy { $0.main.isWordTimed && $0.main.hasEffectiveWordTiming })
        let fullText = doc.groups.map(\.main.text).joined(separator: "\n")
        XCTAssertTrue(fullText.contains("electroencephalographically"))
        XCTAssertTrue(fullText.contains("2026年"))
        XCTAssertTrue(fullText.contains("서울"))
        XCTAssertTrue(fullText.contains("FM98.5"))
        XCTAssertTrue(fullText.contains("coração"))
        XCTAssertTrue(fullText.contains("łódź"))
        XCTAssertTrue(fullText.contains("færøerne"))
        XCTAssertTrue(fullText.contains("příliš"))
        XCTAssertTrue(fullText.contains("Ωmega"))
        XCTAssertTrue(fullText.contains("المدينة"))
        XCTAssertTrue(fullText.contains("אורות"))
        XCTAssertTrue(fullText.contains("cafe\u{0301}"))
        XCTAssertTrue(fullText.contains("👩\u{200D}👩\u{200D}👧\u{200D}👦"))
        XCTAssertTrue(fullText.contains("🇯🇵"))
        XCTAssertTrue(fullText.contains("1\u{FE0F}\u{20E3}"))
        XCTAssertTrue(doc.groups.allSatisfy { !$0.main.translations.isEmpty })
    }
}
