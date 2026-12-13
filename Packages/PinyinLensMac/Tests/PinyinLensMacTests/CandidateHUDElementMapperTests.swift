import Foundation
import PinyinLensCore
import XCTest

@testable import PinyinLensMac

/// The reported `1 ...` artifact: a failed translation used to become an
/// empty numbered `…` capsule on screen. These tests pin the policy that
/// no candidate translation ever produces a placeholder element.
final class CandidateHUDElementMapperTests: XCTestCase {
    private func presentation(
        index: Int,
        translation: String?,
        insertionOptions: [String] = [],
        displayOptions: [CandidateTranslationOptionPresentation] = [],
        isSelected: Bool = false
    ) -> CandidateTranslationPresentation {
        CandidateTranslationPresentation(
            index: index,
            candidateText: "候选\(index)",
            translation: translation,
            insertionOptions: insertionOptions,
            displayOptions: displayOptions,
            isSelected: isSelected
        )
    }

    // MARK: Selected scope

    func testSelectedScopeMapsValidTranslation() {
        let elements = CandidateHUDElementMapper.elements(
            from: [
                presentation(index: 0, translation: "안녕하세요", isSelected: true),
            ],
            scope: .selected
        )

        XCTAssertEqual(elements.count, 1)
        XCTAssertEqual(elements.first?.number, 1)
        XCTAssertEqual(elements.first?.text, "안녕하세요")
    }

    func testSelectedScopeNeverEmitsPlaceholderForFailedTranslation() {
        let elements = CandidateHUDElementMapper.elements(
            from: [
                presentation(index: 0, translation: nil, isSelected: true),
                presentation(index: 1, translation: nil),
            ],
            scope: .selected
        )

        XCTAssertTrue(
            elements.isEmpty,
            "A failed translation must not become a `…` placeholder element"
        )
    }

    func testSelectedScopeNeverEmitsPlaceholderForEmptyTranslation() {
        let elements = CandidateHUDElementMapper.elements(
            from: [
                presentation(index: 0, translation: "", isSelected: true),
            ],
            scope: .selected
        )

        XCTAssertTrue(elements.isEmpty)
    }

    func testSelectedScopeFallsBackToFirstCandidateWhenNoneSelected() {
        let elements = CandidateHUDElementMapper.elements(
            from: [
                presentation(index: 0, translation: "first"),
                presentation(index: 1, translation: "second"),
            ],
            scope: .selected
        )

        XCTAssertEqual(elements.count, 1)
        XCTAssertEqual(elements.first?.text, "first")
    }

    func testSelectedScopeMapsInsertionOptions() {
        let elements = CandidateHUDElementMapper.elements(
            from: [
                presentation(
                    index: 0,
                    translation: "design",
                    insertionOptions: ["design", "plan"],
                    isSelected: true
                ),
            ],
            scope: .selected
        )

        XCTAssertEqual(
            elements.map(\.text),
            ["design", "plan"]
        )
        XCTAssertEqual(
            elements.map(\.number),
            [1, 2]
        )
    }

    func testSelectedScopeMapsDisplayOptionsWithPartsOfSpeech() {
        let elements = CandidateHUDElementMapper.elements(
            from: [
                presentation(
                    index: 0,
                    translation: "design",
                    displayOptions: [
                        CandidateTranslationOptionPresentation(
                            text: "design",
                            partsOfSpeech: [.noun, .verb]
                        ),
                    ],
                    isSelected: true
                ),
            ],
            scope: .selected
        )

        XCTAssertEqual(elements.count, 1)
        XCTAssertEqual(elements.first?.text, "design")
        XCTAssertEqual(elements.first?.partsOfSpeech, [.noun, .verb])
    }

    // MARK: Row scope

    func testRowScopeDropsFailedRowsWithoutPlaceholders() {
        let elements = CandidateHUDElementMapper.elements(
            from: [
                presentation(index: 0, translation: "and"),
                presentation(index: 1, translation: nil),
                presentation(index: 2, translation: "side by side", isSelected: true),
            ],
            scope: .row
        )

        XCTAssertEqual(
            elements.map(\.text),
            ["and", "side by side"]
        )
        // Numbers keep the original candidate positions.
        XCTAssertEqual(
            elements.map(\.number),
            [1, 3]
        )
        XCTAssertEqual(
            elements.map(\.isSelected),
            [false, true]
        )
    }

    func testRowScopeWithAllFailedTranslationsIsEmpty() {
        let elements = CandidateHUDElementMapper.elements(
            from: [
                presentation(index: 0, translation: nil),
                presentation(index: 1, translation: nil),
                presentation(index: 2, translation: nil),
            ],
            scope: .row
        )

        XCTAssertTrue(
            elements.isEmpty,
            "An all-failed row must never render `1 ...`-style placeholders"
        )
    }

    func testRowScopeDropsEmptyTranslationStrings() {
        let elements = CandidateHUDElementMapper.elements(
            from: [
                presentation(index: 0, translation: ""),
                presentation(index: 1, translation: "ok"),
            ],
            scope: .row
        )

        XCTAssertEqual(elements.map(\.text), ["ok"])
        XCTAssertEqual(elements.map(\.number), [2])
    }

    // MARK: Shared

    func testEmptyInputProducesNoElements() {
        XCTAssertTrue(
            CandidateHUDElementMapper.elements(
                from: [],
                scope: .selected
            ).isEmpty
        )
        XCTAssertTrue(
            CandidateHUDElementMapper.elements(
                from: [],
                scope: .row
            ).isEmpty
        )
    }
}