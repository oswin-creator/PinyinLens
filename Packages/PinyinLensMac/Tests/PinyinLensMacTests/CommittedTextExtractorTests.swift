import Foundation
import XCTest

@testable import PinyinLensMac

final class CommittedTextExtractorTests: XCTestCase {
    // MARK: Complete-word diff extraction

    func testExtractsCompleteCommittedWordFromGrowth() {
        // The user typed "xuexi" after "今天" and committed "学习".
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: "今天",
                beforeLocation: 2,
                after: "今天学习",
                afterLocation: 4,
                fallbackCandidate: nil
            ),
            "学习"
        )
    }

    func testDiffWinsOverHalfObservedCandidate() {
        // Polling only sampled the first half "学"; the on-screen diff proves
        // the full committed word is "学习".
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: "今天",
                beforeLocation: 2,
                after: "今天学习",
                afterLocation: 4,
                fallbackCandidate: "学"
            ),
            "学习"
        )
    }

    func testExtractsWordAfterExistingSentence() {
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: "今天天气不错，",
                beforeLocation: 7,
                after: "今天天气不错，我想你",
                afterLocation: 10,
                fallbackCandidate: nil
            ),
            "我想你"
        )
    }

    func testTrimsSurroundingWhitespaceAndPunctuation() {
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: "你好",
                beforeLocation: 2,
                after: "你好 世界。 ",
                afterLocation: 7,
                fallbackCandidate: nil
            ),
            "世界"
        )
    }

    func testExtractsFromEmptyDocument() {
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: "",
                beforeLocation: 0,
                after: "学习",
                afterLocation: 2,
                fallbackCandidate: nil
            ),
            "学习"
        )
    }

    func testHandlesWindowTruncationShift() {
        // Both snapshots are 32-character windows over a longer document:
        // the "before" window ends where the composition begins, the "after"
        // window is shifted forward by the committed word.
        let document = "abcdefghijklmnopqrstuvwxyz" + "abcde"
        // 31 chars, non-periodic so only the true shift matches.
        XCTAssertEqual(document.count, 31)
        let before = document
        let after = document + "学习"
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: before,
                beforeLocation: 31,
                after: after,
                afterLocation: 33,
                fallbackCandidate: nil
            ),
            "学习"
        )
    }

    // MARK: Cancelled / unchanged

    func testUnchangedTextMeansCancelled() {
        // Esc: both snapshots readable and identical → no committed word.
        XCTAssertNil(
            CommittedTextExtractor.extractCommittedText(
                before: "今天",
                beforeLocation: 2,
                after: "今天",
                afterLocation: 2,
                fallbackCandidate: "学习"
            )
        )
    }

    func testCaretNotAdvancedWithUnchangedTextMeansCancelled() {
        XCTAssertNil(
            CommittedTextExtractor.extractCommittedText(
                before: "abc",
                beforeLocation: 3,
                after: "abc",
                afterLocation: 1,
                fallbackCandidate: "学习"
            )
        )
    }

    func testDeletedTextMeansNoCommit() {
        XCTAssertNil(
            CommittedTextExtractor.extractCommittedText(
                before: "今天学习",
                beforeLocation: 4,
                after: "今天",
                afterLocation: 2,
                fallbackCandidate: "学习"
            )
        )
    }

    func testSameLengthReplacementMeansNoCommit() {
        XCTAssertNil(
            CommittedTextExtractor.extractCommittedText(
                before: "学习",
                beforeLocation: 2,
                after: "练习",
                afterLocation: 2,
                fallbackCandidate: "学习"
            )
        )
    }

    func testConfirmsNoCommitOnlyWhenBothReadable() {
        XCTAssertTrue(
            CommittedTextExtractor.confirmsNoCommit(
                before: "今天",
                beforeLocation: 2,
                after: "今天",
                afterLocation: 2
            )
        )
        XCTAssertFalse(
            CommittedTextExtractor.confirmsNoCommit(
                before: nil,
                beforeLocation: nil,
                after: "今天",
                afterLocation: 2
            )
        )
        XCTAssertFalse(
            CommittedTextExtractor.confirmsNoCommit(
                before: "今天",
                beforeLocation: 2,
                after: nil,
                afterLocation: nil
            )
        )
        XCTAssertFalse(
            CommittedTextExtractor.confirmsNoCommit(
                before: "今天",
                beforeLocation: 2,
                after: "今天学习",
                afterLocation: 4
            )
        )
    }

    // MARK: Host without readable AX text

    func testFallsBackToCandidateWhenBeforeUnreadable() {
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: nil,
                beforeLocation: nil,
                after: "今天学习",
                afterLocation: 4,
                fallbackCandidate: "学习"
            ),
            "学习"
        )
    }

    func testFallsBackToCandidateWhenAfterUnreadable() {
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: "今天",
                beforeLocation: 2,
                after: nil,
                afterLocation: nil,
                fallbackCandidate: "学习"
            ),
            "学习"
        )
    }

    func testFallbackIsTrimmedAndEmptyBecomesNil() {
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: nil,
                beforeLocation: nil,
                after: nil,
                afterLocation: nil,
                fallbackCandidate: "  学习 "
            ),
            "学习"
        )
        XCTAssertNil(
            CommittedTextExtractor.extractCommittedText(
                before: nil,
                beforeLocation: nil,
                after: nil,
                afterLocation: nil,
                fallbackCandidate: "   "
            )
        )
        XCTAssertNil(
            CommittedTextExtractor.extractCommittedText(
                before: nil,
                beforeLocation: nil,
                after: nil,
                afterLocation: nil,
                fallbackCandidate: nil
            )
        )
    }

    // MARK: Filtered fragments

    func testPureAsciiFragmentIsFiltered() {
        XCTAssertNil(
            CommittedTextExtractor.extractCommittedText(
                before: "hi",
                beforeLocation: 2,
                after: "hihello",
                afterLocation: 7,
                fallbackCandidate: nil
            )
        )
    }

    func testPurePunctuationFragmentIsFiltered() {
        XCTAssertNil(
            CommittedTextExtractor.extractCommittedText(
                before: "你好",
                beforeLocation: 2,
                after: "你好，。！",
                afterLocation: 5,
                fallbackCandidate: nil
            )
        )
    }

    func testOversizedPasteIsFiltered() {
        let paste = "学习" + String(repeating: "ex", count: 8) // 18 chars.
        XCTAssertGreaterThan(paste.count, CommittedTextExtractor.maximumFragmentLength)
        XCTAssertNil(
            CommittedTextExtractor.extractCommittedText(
                before: "",
                beforeLocation: 0,
                after: paste,
                afterLocation: paste.count,
                fallbackCandidate: nil
            )
        )
    }

    func testWhitespaceOnlyGrowthIsFiltered() {
        XCTAssertNil(
            CommittedTextExtractor.extractCommittedText(
                before: "你好",
                beforeLocation: 2,
                after: "你好   ",
                afterLocation: 5,
                fallbackCandidate: nil
            )
        )
    }

    func testFragmentExactlyAtLimitIsKept() {
        let word = String(repeating: "学", count: 16)
        XCTAssertEqual(word.count, 16)
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: "",
                beforeLocation: 0,
                after: word,
                afterLocation: 16,
                fallbackCandidate: nil
            ),
            word
        )
    }

    // MARK: Chinese run extraction

    func testExtractsLongestChineseRunFromMixedFragment() {
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: "他说",
                beforeLocation: 2,
                after: "他说学习很好",
                afterLocation: 6,
                fallbackCandidate: nil
            ),
            "学习很好"
        )
    }

    func testNonCJKCharactersBreakTheChineseRun() {
        // "学" and "习" are separated by ASCII; only the longest run wins.
        XCTAssertEqual(
            CommittedTextExtractor.extractCommittedText(
                before: "",
                beforeLocation: 0,
                after: "学abc习",
                afterLocation: 6,
                fallbackCandidate: nil
            ),
            "学"
        )
    }
}
