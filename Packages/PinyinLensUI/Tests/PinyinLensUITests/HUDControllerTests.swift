import AppKit
import PinyinLensCore
import XCTest
@testable import PinyinLensUI

final class HUDControllerTests: XCTestCase {
    @MainActor
    func testHUDShowsWithoutCaretGeometryWhenCandidateHasRoomBelow()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        let expectedPanelMinY = screen.frame.minY + 30 + 32 + 7 + 48
        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: quartzRect(
                screen: screen,
                minY: screen.frame.minY + 30,
                width: 180,
                height: 32
            ),
            inputCaretRect: nil,
            position: .automatic,
            spacing: 7,
            revision: 1,
            hidesOnAutomaticFlip: true
        )
        await waitUntil {
            panel.isVisible
                && abs(panel.frame.minY - expectedPanelMinY) < 0.5
        }

        XCTAssertEqual(
            panel.frame.minY,
            expectedPanelMinY,
            accuracy: 0.5
        )
    }

    @MainActor
    func testHUDHidesWithoutCaretGeometryWhenCandidateHasNoRoomBelow()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: quartzRect(
                screen: screen,
                minY: screen.frame.minY + 20,
                width: 180,
                height: 32
            ),
            inputCaretRect: nil,
            position: .automatic,
            spacing: 7,
            revision: 1,
            hidesOnAutomaticFlip: true
        )
        await waitUntil { !panel.isVisible }

        XCTAssertFalse(panel.isVisible)
    }

    @MainActor
    func testHUDUsesCandidateSurfaceWhenFlippedWithoutCaret()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }
        hud.setHorizontalOffset(0)
        let surface = quartzRect(
            screen: screen,
            minY: screen.frame.minY + 16,
            width: screen.visibleFrame.width - 200,
            height: 36,
            xOffset: 100
        )

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: quartzRect(
                screen: screen,
                minY: screen.frame.minY + 20,
                width: 180,
                height: 32
            ),
            inputCaretRect: nil,
            candidateSurfaceRect: surface,
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        XCTAssertTrue(panel.isVisible)
        XCTAssertGreaterThanOrEqual(panel.frame.minY, screen.frame.minY + 52 + 48)
    }

    @MainActor
    func testThreeCommittedCardsFollowBottomRowWithoutCaretEvenWhenFirstResultArrivesLast()
        throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }
        let first = UUID()
        let bottom = screen.frame.minY
        let right = screen.visibleFrame.width - 100
        func commit(_ id: UUID, _ word: String, _ translation: String?, y: CGFloat) {
            hud.upsertCommittedCard(
                id: id, sourceText: word, translation: translation,
                anchorRect: quartzRect(
                    screen: screen, minY: bottom + y,
                    width: 80, height: 32, xOffset: right
                ),
                candidateSurfaceRect: quartzRect(
                    screen: screen, minY: bottom + y - 2,
                    width: 480, height: 36, xOffset: right - 380
                ),
                lingerDuration: 4.5, keepMultiple: true
            )
        }
        // Initially the panel fits below the bar. After a wrap the bar
        // moves down and the old panel position would cover the new row.
        commit(first, "通常", nil, y: 105)
        XCTAssertTrue(panel.isVisible)
        XCTAssertLessThan(panel.frame.maxY, bottom + 105)
        commit(UUID(), "马上", "바로", y: 20)
        XCTAssertGreaterThanOrEqual(panel.frame.minY, bottom + 54 + 48)
        commit(UUID(), "不行", "안돼.", y: 20)
        commit(first, "通常", "보통처럼", y: 105)
        hud.clearLiveCandidates(animated: false)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(hud.contentModel.committedCards.count, 3)
        XCTAssertGreaterThanOrEqual(panel.frame.minY, bottom + 54 + 48)
        XCTAssertLessThanOrEqual(panel.frame.maxX, screen.visibleFrame.maxX + 0.5)
    }

    @MainActor
    func testFirstCommittedCardWithoutCaretDoesNotTreatHighlightAsInputLine() throws {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }
        let bottom = screen.frame.minY
        hud.upsertCommittedCard(
            id: UUID(), sourceText: "不行", translation: "안돼.",
            anchorRect: quartzRect(screen: screen, minY: bottom + 15, width: 100, height: 32),
            lingerDuration: 4.5, keepMultiple: true
        )
        XCTAssertTrue(panel.isVisible)
        XCTAssertGreaterThanOrEqual(panel.frame.minY, bottom + 47 + 48)

        // The next candidate opens before its translation is available.
        // Existing cards must follow that layout even without live items.
        hud.clearLiveCandidates(animated: false)
        hud.updateLayout(
            screenRect: quartzRect(screen: screen, minY: bottom + 20, width: 100, height: 32),
            inputCaretRect: quartzRect(screen: screen, minY: bottom + 72, width: 0, height: 24)
        )
        XCTAssertGreaterThanOrEqual(panel.frame.minY, bottom + 72 + 24 + 24)
        XCTAssertEqual(hud.contentModel.committedCards.count, 1)
    }

    @MainActor
    func testHUDUsesInputFieldFrameWhenChoosingSide()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }
        let candidateMinY = screen.visibleFrame.minY + 400
        let expectedPanelMinY = candidateMinY + 32 + 7

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: quartzRect(
                screen: screen,
                minY: candidateMinY,
                width: 180,
                height: 32
            ),
            inputCaretRect: nil,
            inputFieldRect: quartzRect(
                screen: screen,
                minY: screen.visibleFrame.minY + 150,
                width: 900,
                height: 160
            ),
            candidateSurfaceRect: quartzRect(
                screen: screen,
                minY: candidateMinY - 2,
                width: 900,
                height: 36
            ),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil {
            panel.isVisible
                && abs(panel.frame.minY - expectedPanelMinY) < 0.5
        }

        XCTAssertEqual(
            panel.frame.minY,
            expectedPanelMinY,
            accuracy: 0.5
        )
    }

    @MainActor
    func testHUDDoesNotEnterWhenInitialPlacementNeedsProtection()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: quartzRect(
                screen: screen,
                minY: screen.frame.minY + 20,
                width: 180,
                height: 32
            ),
            inputCaretRect: quartzRect(
                screen: screen,
                minY: screen.frame.minY + 60,
                width: 0,
                height: 24,
                xOffset: 350
            ),
            position: .automatic,
            spacing: 7,
            revision: 1,
            hidesOnAutomaticFlip: true
        )
        await waitUntil { !panel.isVisible }

        XCTAssertFalse(panel.isVisible)
    }

    @MainActor
    func testHUDHidesAndRestoresOnAutomaticFlipProtection() async throws {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        let safeCandidate = quartzRect(
            screen: screen,
            minY: screen.visibleFrame.minY + 400,
            width: 180,
            height: 32
        )
        let safeCaret = quartzRect(
            screen: screen,
            minY: screen.visibleFrame.minY + 300,
            width: 0,
            height: 24,
            xOffset: 350
        )
        let flippedCandidate = quartzRect(
            screen: screen,
            minY: screen.frame.minY + 20,
            width: 180,
            height: 32
        )
        let flippedCaret = quartzRect(
            screen: screen,
            minY: screen.frame.minY + 60,
            width: 0,
            height: 24,
            xOffset: 350
        )

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: safeCandidate,
            inputCaretRect: safeCaret,
            position: .automatic,
            spacing: 7,
            revision: 1,
            hidesOnAutomaticFlip: true
        )
        await waitUntil { panel.isVisible }
        XCTAssertTrue(panel.isVisible)

        hud.updateLayout(
            screenRect: flippedCandidate,
            inputCaretRect: flippedCaret
        )
        await waitUntil { !panel.isVisible }
        XCTAssertFalse(panel.isVisible)

        hud.updateLayout(
            screenRect: safeCandidate,
            inputCaretRect: safeCaret
        )
        await waitUntil { panel.isVisible }
        XCTAssertTrue(panel.isVisible)
    }

    // MARK: - Post-commit linger

    @MainActor
    func testBeginLingerWithNonPositiveDurationHidesImmediately()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        hud.beginLinger(duration: 0)

        XCTAssertFalse(hud.isLingering)
        await waitUntil { !panel.isVisible }
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor
    func testBeginLingerKeepsPanelVisibleThenHidesAfterDuration()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        hud.beginLinger(duration: 0.15)
        XCTAssertTrue(hud.isLingering)

        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(hud.isLingering)

        await waitUntil { !panel.isVisible }
        XCTAssertFalse(hud.isLingering)
    }

    @MainActor
    func testNewResultDuringLingerReplacesContentAndCancelsTimer()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        hud.beginLinger(duration: 0.25)
        XCTAssertTrue(hud.isLingering)

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Supper")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 2
        )
        XCTAssertFalse(hud.isLingering)

        await waitUntil { panel.isVisible }
        // The cancelled linger timer must not hide the new result.
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(
            hud.contentModel.items.contains {
                $0.text == "Supper"
            }
        )
    }

    @MainActor
    func testHideDuringLingerCancelsPendingTimer() async throws {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        hud.beginLinger(duration: 0.15)
        XCTAssertTrue(hud.isLingering)

        hud.hide(animated: false)
        XCTAssertFalse(hud.isLingering)
        await waitUntil { !panel.isVisible }

        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor
    func testBeginUpdateDuringLingerKeepsPreviousTextReadable()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        hud.beginLinger(duration: 0.6)
        hud.beginUpdate()

        // The stale-dimming path would normally fade text after ~80ms.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(hud.contentModel.textOpacity, 1.0, accuracy: 0.001)
        XCTAssertTrue(
            hud.contentModel.items.contains {
                $0.text == "Dinner"
            }
        )
    }

    @MainActor
    func testBeginUpdateWithoutLingerStillDimsStaleText() async throws {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        hud.beginUpdate()
        await waitUntil { hud.contentModel.textOpacity < 0.9 }

        XCTAssertEqual(hud.contentModel.textOpacity, 0.3, accuracy: 0.001)
    }

    @MainActor
    func testBeginLingerWhenPanelHiddenLeavesItHidden() async throws {
        let (hud, _panel, _screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.beginLinger(duration: 0.2)

        XCTAssertFalse(hud.isLingering)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(_panel.isVisible)
    }

    // MARK: - Committed-word card queue

    @MainActor
    func testCommittedCardsFadeIndividuallyOnTheirOwnCountdowns()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "候选")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        let anchor = safeCandidateRect(screen: screen)
        let idA = UUID()
        let idB = UUID()
        hud.upsertCommittedCard(
            id: idA,
            sourceText: "学习",
            translation: "공부하다",
            anchorRect: anchor,
            lingerDuration: 0.3,
            keepMultiple: true
        )
        try await Task.sleep(for: .milliseconds(120))
        hud.upsertCommittedCard(
            id: idB,
            sourceText: "苹果",
            translation: "사과",
            anchorRect: anchor,
            lingerDuration: 0.3,
            keepMultiple: true
        )
        XCTAssertEqual(
            hud.contentModel.committedCards.map(\.id),
            [idA, idB]
        )

        // A's countdown (armed first) expires before B's, while B keeps
        // the panel alive.
        await waitUntil {
            hud.contentModel.committedCards.map(\.id) == [idB]
        }
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(
            hud.contentModel.committedCards.map(\.id),
            [idB]
        )

        // Clear the live candidate; the card alone still holds the panel.
        hud.clearLiveCandidates(animated: false)
        XCTAssertTrue(hud.contentModel.items.isEmpty)
        XCTAssertEqual(
            hud.contentModel.committedCards.map(\.id),
            [idB]
        )
        XCTAssertTrue(panel.isVisible)

        // Only when B's own countdown expires does the panel hide.
        await waitUntil { !panel.isVisible }
        XCTAssertTrue(hud.contentModel.committedCards.isEmpty)
    }

    @MainActor
    func testCommittedCardQueueEvictsOldestBeyondMaximum()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "候选")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        let anchor = safeCandidateRect(screen: screen)
        var ids: [UUID] = []
        for index in 0..<(HUDController.maximumCommittedCards + 1) {
            let id = UUID()
            ids.append(id)
            hud.upsertCommittedCard(
                id: id,
                sourceText: "词\(index)",
                translation: "译\(index)",
                anchorRect: anchor,
                lingerDuration: 1.0,
                keepMultiple: true
            )
        }

        XCTAssertEqual(HUDController.maximumCommittedCards, 6)
        XCTAssertEqual(hud.contentModel.committedCards.count, 6)
        XCTAssertEqual(
            hud.contentModel.committedCards.map(\.id),
            Array(ids.dropFirst())
        )
    }

    @MainActor
    func testSingleCardModeReplacesExistingCard() async throws {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "候选")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        let anchor = safeCandidateRect(screen: screen)
        let idA = UUID()
        let idB = UUID()
        hud.upsertCommittedCard(
            id: idA,
            sourceText: "学习",
            translation: "甲译",
            anchorRect: anchor,
            lingerDuration: 0.5,
            keepMultiple: true
        )
        hud.upsertCommittedCard(
            id: idB,
            sourceText: "苹果",
            translation: "乙译",
            anchorRect: anchor,
            lingerDuration: 0.5,
            keepMultiple: false
        )

        XCTAssertEqual(
            hud.contentModel.committedCards.map(\.id),
            [idB]
        )
        XCTAssertEqual(
            hud.contentModel.committedCards.first?.translation,
            "乙译"
        )
    }

    @MainActor
    func testClearLiveCandidatesKeepsCommittedCards() async throws {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "候选")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        let id = UUID()
        hud.upsertCommittedCard(
            id: id,
            sourceText: "学习",
            translation: "공부하다",
            anchorRect: safeCandidateRect(screen: screen),
            lingerDuration: 0.4,
            keepMultiple: true
        )
        hud.clearLiveCandidates(animated: false)

        XCTAssertTrue(hud.contentModel.items.isEmpty)
        XCTAssertEqual(
            hud.contentModel.committedCards.map(\.id),
            [id]
        )
        XCTAssertTrue(panel.isVisible)

        // The card's own countdown still ends the session.
        await waitUntil { !panel.isVisible }
        XCTAssertTrue(hud.contentModel.committedCards.isEmpty)
    }

    @MainActor
    func testHideAllClearsCardsAndLiveItemsAtOnce() async throws {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "候选")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        hud.upsertCommittedCard(
            id: UUID(),
            sourceText: "学习",
            translation: "공부하다",
            anchorRect: safeCandidateRect(screen: screen),
            lingerDuration: 1.0,
            keepMultiple: true
        )
        hud.hideAll(animated: false)

        XCTAssertTrue(hud.contentModel.committedCards.isEmpty)
        XCTAssertTrue(hud.contentModel.items.isEmpty)
        XCTAssertFalse(panel.isVisible)

        // Cancelled countdowns must never resurrect the panel later.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor
    func testPendingCardTurnsTranslatedAndRestartsOwnCountdown()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "候选")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        let id = UUID()
        hud.upsertCommittedCard(
            id: id,
            sourceText: "学习",
            translation: nil,
            anchorRect: safeCandidateRect(screen: screen),
            lingerDuration: 0.4,
            keepMultiple: true
        )
        XCTAssertEqual(
            hud.contentModel.committedCards.first?.isPending,
            true
        )

        try await Task.sleep(for: .milliseconds(200))
        hud.upsertCommittedCard(
            id: id,
            sourceText: "学习",
            translation: "공부하다",
            anchorRect: safeCandidateRect(screen: screen),
            lingerDuration: 0.4,
            keepMultiple: true
        )
        XCTAssertFalse(
            hud.contentModel.committedCards.first?.isPending ?? true
        )

        // The fresh countdown starts when the translation arrives, so the
        // card is still present midway through it, and disappears shortly
        // after the linger elapses.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(
            hud.contentModel.committedCards.map(\.id),
            [id]
        )
        await waitUntil { hud.contentModel.committedCards.isEmpty }
    }

    @MainActor
    func testUpsertCommittedCardRemovesDuplicateLiveCandidate()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "study")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        hud.upsertCommittedCard(
            id: UUID(),
            sourceText: "学习",
            translation: "study",
            anchorRect: safeCandidateRect(screen: screen),
            lingerDuration: 0.5,
            keepMultiple: true
        )

        // The word must not appear in both areas at once.
        XCTAssertFalse(
            hud.contentModel.items.contains { $0.text == "study" }
        )
        XCTAssertEqual(hud.contentModel.committedCards.count, 1)
        XCTAssertTrue(panel.isVisible)
    }

    // MARK: - Horizontal offset

    @MainActor
    func testHUDDefaultsToRightwardOffsetOfEighteenPoints()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        XCTAssertEqual(
            hud.horizontalOffset,
            HUDController.defaultHorizontalOffset
        )
        XCTAssertEqual(
            HUDController.defaultHorizontalOffset,
            18
        )

        let candidate = safeCandidateRect(screen: screen)
        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: candidate,
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        XCTAssertEqual(
            panel.frame.minX,
            candidate.minX + 18,
            accuracy: 0.5
        )
    }

    @MainActor
    func testHUDHorizontalOffsetClampsAtRightScreenEdge()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }
        hud.setHorizontalOffset(60)

        // Park the candidate bar against the right edge of the visible
        // frame; the offset must clamp, never push the panel off screen.
        let candidate = CGRect(
            x: screen.visibleFrame.maxX - 190,
            y: screen.frame.maxY
                - (screen.visibleFrame.minY + 400)
                - 32,
            width: 180,
            height: 32
        )
        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: candidate,
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        XCTAssertLessThanOrEqual(
            panel.frame.maxX,
            screen.visibleFrame.maxX + 0.5
        )
        XCTAssertGreaterThanOrEqual(
            panel.frame.minX,
            screen.visibleFrame.minX - 0.5
        )
    }

    @MainActor
    func testSetHorizontalOffsetClampsAndApplies() async throws {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }

        hud.setHorizontalOffset(-10)
        XCTAssertEqual(hud.horizontalOffset, 0)
        hud.setHorizontalOffset(500)
        XCTAssertEqual(hud.horizontalOffset, 60)
        hud.setHorizontalOffset(.nan)
        XCTAssertEqual(
            hud.horizontalOffset,
            HUDController.defaultHorizontalOffset
        )

        hud.setHorizontalOffset(0)
        let candidate = safeCandidateRect(screen: screen)
        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: candidate,
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }
        XCTAssertEqual(panel.frame.minX, candidate.minX, accuracy: 0.5)
    }

    @MainActor
    private func safeCandidateRect(screen: NSScreen) -> CGRect {
        quartzRect(
            screen: screen,
            minY: screen.visibleFrame.minY + 400,
            width: 180,
            height: 32
        )
    }

    // MARK: - Capsule hit regions, click-through & dragging

    @MainActor
    func testPointerPassthroughOnlyAcceptsVisibleCapsuleSurface()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }
        hud.setHorizontalOffset(0)
        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        let regions = hud.currentHitRegions()
        XCTAssertEqual(regions.capsuleRects.count, 1)
        let capsule = try XCTUnwrap(regions.capsuleRects.first)
        XCTAssertGreaterThan(panel.frame.width - capsule.maxX, 0.5)

        let panelOrigin = panel.frame.origin
        let insidePoint = CGPoint(
            x: panelOrigin.x + capsule.midX,
            y: panelOrigin.y + capsule.midY
        )
        let paddingPoint = CGPoint(
            x: panelOrigin.x + panel.frame.width - 1,
            y: panelOrigin.y + capsule.midY
        )
        let cornerPoint = CGPoint(
            x: panelOrigin.x + 0.5,
            y: panelOrigin.y + 0.5
        )

        hud.refreshPointerPassthrough(at: insidePoint)
        XCTAssertFalse(panel.ignoresMouseEvents)
        hud.refreshPointerPassthrough(at: paddingPoint)
        XCTAssertTrue(panel.ignoresMouseEvents)
        hud.refreshPointerPassthrough(at: cornerPoint)
        XCTAssertTrue(panel.ignoresMouseEvents)
        hud.refreshPointerPassthrough(at: insidePoint)
        XCTAssertFalse(panel.ignoresMouseEvents)

        XCTAssertNotNil(
            panel.contentView?.hitTest(
                CGPoint(x: capsule.midX, y: capsule.midY)
            )
        )
        XCTAssertNil(
            panel.contentView?.hitTest(
                CGPoint(
                    x: panel.frame.width - 1,
                    y: capsule.midY
                )
            )
        )
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
    }

    @MainActor
    func testHUDDragMovesPanelAndManualOriginSurvivesAutomaticUpdates()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }
        hud.setHorizontalOffset(0)
        let candidate = safeCandidateRect(screen: screen)
        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: candidate,
            inputCaretRect: nil,
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        let initialOrigin = panel.frame.origin
        let startMouse = CGPoint(
            x: initialOrigin.x + 40,
            y: initialOrigin.y + panel.frame.height / 2
        )
        let dragDelta = CGPoint(x: -120, y: 70)
        hud.beginUserDrag(at: startMouse)
        hud.updateUserDrag(
            to: CGPoint(
                x: startMouse.x + dragDelta.x,
                y: startMouse.y + dragDelta.y
            )
        )
        hud.endUserDrag()

        let manualOrigin = CGPoint(
            x: initialOrigin.x + dragDelta.x,
            y: initialOrigin.y + dragDelta.y
        )
        XCTAssertEqual(
            panel.frame.origin.x,
            manualOrigin.x,
            accuracy: 0.5
        )
        XCTAssertEqual(
            panel.frame.origin.y,
            manualOrigin.y,
            accuracy: 0.5
        )

        // A later candidate move must not pull the dragged HUD back.
        hud.updateLayout(
            screenRect: quartzRect(
                screen: screen,
                minY: screen.visibleFrame.minY + 320,
                width: 180,
                height: 32,
                xOffset: 460
            ),
            inputCaretRect: nil
        )
        XCTAssertEqual(
            panel.frame.origin.x,
            manualOrigin.x,
            accuracy: 0.5
        )
        XCTAssertEqual(
            panel.frame.origin.y,
            manualOrigin.y,
            accuracy: 0.5
        )

        // Adding a committed card re-measures width but keeps the drag.
        hud.upsertCommittedCard(
            id: UUID(),
            sourceText: "学习",
            translation: "공부하다",
            anchorRect: candidate,
            lingerDuration: 5,
            keepMultiple: true
        )
        XCTAssertEqual(hud.contentModel.committedCards.count, 1)
        XCTAssertEqual(
            panel.frame.origin.x,
            manualOrigin.x,
            accuracy: 0.5
        )
        XCTAssertEqual(
            panel.frame.origin.y,
            manualOrigin.y,
            accuracy: 0.5
        )

        // Fully hiding clears the manual position; the next presentation
        // returns to automatic placement.
        hud.hide(animated: false)
        await waitUntil { !panel.isVisible }
        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: candidate,
            inputCaretRect: nil,
            position: .automatic,
            spacing: 7,
            revision: 2
        )
        await waitUntil {
            panel.isVisible
                && abs(panel.frame.origin.x - initialOrigin.x) < 0.5
                && abs(panel.frame.origin.y - initialOrigin.y) < 0.5
        }
        XCTAssertEqual(
            panel.frame.origin.x,
            initialOrigin.x,
            accuracy: 0.5
        )
        XCTAssertEqual(
            panel.frame.origin.y,
            initialOrigin.y,
            accuracy: 0.5
        )
    }

    @MainActor
    func testHUDSubThresholdPressDoesNotPinManualPosition()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }
        hud.setHorizontalOffset(0)
        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        let initialOrigin = panel.frame.origin
        let startMouse = CGPoint(
            x: initialOrigin.x + 20,
            y: initialOrigin.y + 10
        )
        hud.beginUserDrag(at: startMouse)
        hud.updateUserDrag(
            to: CGPoint(
                x: startMouse.x + 1,
                y: startMouse.y + 1
            )
        )
        hud.endUserDrag()
        XCTAssertEqual(
            panel.frame.origin.x,
            initialOrigin.x,
            accuracy: 0.5
        )
        XCTAssertEqual(
            panel.frame.origin.y,
            initialOrigin.y,
            accuracy: 0.5
        )

        let movedCandidate = quartzRect(
            screen: screen,
            minY: screen.visibleFrame.minY + 400,
            width: 180,
            height: 32,
            xOffset: 520
        )
        hud.updateLayout(
            screenRect: movedCandidate,
            inputCaretRect: nil
        )
        await waitUntil {
            abs(panel.frame.minX - movedCandidate.minX) < 0.5
        }
        XCTAssertEqual(
            panel.frame.minX,
            movedCandidate.minX,
            accuracy: 0.5
        )
    }

    @MainActor
    func testHUDDragClampsPanelInsideVisibleFrame()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }
        hud.setHorizontalOffset(0)
        hud.show(
            items: [HUDItem(id: 0, number: 1, text: "Dinner")],
            near: safeCandidateRect(screen: screen),
            position: .automatic,
            spacing: 7,
            revision: 1
        )
        await waitUntil { panel.isVisible }

        let origin = panel.frame.origin
        hud.beginUserDrag(
            at: CGPoint(x: origin.x + 20, y: origin.y + 10)
        )
        hud.updateUserDrag(to: CGPoint(x: -10_000, y: -10_000))
        hud.endUserDrag()
        XCTAssertEqual(
            panel.frame.minX,
            screen.visibleFrame.minX,
            accuracy: 0.5
        )
        XCTAssertEqual(
            panel.frame.minY,
            screen.visibleFrame.minY,
            accuracy: 0.5
        )

        hud.beginUserDrag(
            at: CGPoint(
                x: panel.frame.midX,
                y: panel.frame.midY
            )
        )
        hud.updateUserDrag(to: CGPoint(x: 100_000, y: 100_000))
        hud.endUserDrag()
        XCTAssertEqual(
            panel.frame.maxX,
            screen.visibleFrame.maxX,
            accuracy: 0.5
        )
        XCTAssertEqual(
            panel.frame.maxY,
            screen.visibleFrame.maxY,
            accuracy: 0.5
        )
    }

    @MainActor
    func testCommittedCardEntryUsesRealInputGeometryNearBottomRight()
        async throws
    {
        let (hud, panel, screen) = try makeHUDFixture()
        defer { hud.hide(animated: false) }
        hud.setHorizontalOffset(0)

        let candidateAppKit = CGRect(
            x: screen.visibleFrame.maxX - 220,
            y: screen.frame.minY + 20,
            width: 180,
            height: 32
        )
        let caretAppKit = CGRect(
            x: screen.visibleFrame.midX,
            y: candidateAppKit.maxY + 10,
            width: 2,
            height: 24
        )
        let fieldAppKit = CGRect(
            x: screen.visibleFrame.minX,
            y: candidateAppKit.minY,
            width: screen.visibleFrame.width,
            height: 120
        )
        func quartz(_ rect: CGRect) -> CGRect {
            CGRect(
                x: rect.minX,
                y: screen.frame.maxY - rect.maxY,
                width: rect.width,
                height: rect.height
            )
        }

        // Bottom-right typing: the candidate bar already sits far to the
        // right of the caret and flips upward into the input row because
        // there is no room below it. The panel has never shown a live
        // preview, so this also checks that the first committed card uses
        // the captured caret geometry instead of the candidate anchor.
        hud.upsertCommittedCard(
            id: UUID(),
            sourceText: "不知道",
            translation: "난 몰라.",
            anchorRect: quartz(candidateAppKit),
            inputCaretRect: quartz(caretAppKit),
            inputFieldRect: quartz(fieldAppKit),
            candidateSurfaceRect: quartz(candidateAppKit),
            candidateLayoutOrientation: .unknown,
            lingerDuration: 5,
            keepMultiple: true
        )
        await waitUntil { panel.isVisible }

        let minimumAboveInputLine =
            caretAppKit.maxY + caretAppKit.height
        XCTAssertGreaterThanOrEqual(
            panel.frame.minY,
            minimumAboveInputLine
        )
        XCTAssertGreaterThanOrEqual(
            panel.frame.minY,
            caretAppKit.maxY
        )
        XCTAssertLessThanOrEqual(
            panel.frame.maxX,
            screen.visibleFrame.maxX + 0.5
        )

        hud.upsertCommittedCard(
            id: UUID(),
            sourceText: "啊",
            translation: "아",
            anchorRect: quartz(candidateAppKit),
            inputCaretRect: quartz(caretAppKit),
            inputFieldRect: quartz(fieldAppKit),
            candidateSurfaceRect: quartz(candidateAppKit),
            candidateLayoutOrientation: .unknown,
            lingerDuration: 5,
            keepMultiple: true
        )
        XCTAssertEqual(hud.contentModel.committedCards.count, 2)
        XCTAssertGreaterThanOrEqual(
            panel.frame.minY,
            minimumAboveInputLine
        )
        XCTAssertLessThanOrEqual(
            panel.frame.maxX,
            screen.visibleFrame.maxX + 0.5
        )

        hud.clearLiveCandidates(animated: false)
        XCTAssertTrue(panel.isVisible)
        XCTAssertGreaterThanOrEqual(
            panel.frame.minY,
            minimumAboveInputLine
        )
    }

    private func quartzRect(
        screen: NSScreen,
        minY: CGFloat,
        width: CGFloat,
        height: CGFloat,
        xOffset: CGFloat = 300
    ) -> CGRect {
        CGRect(
            x: screen.visibleFrame.minX + xOffset,
            y: screen.frame.maxY - minY - height,
            width: width,
            height: height
        )
    }

    @MainActor
    private func waitUntil(
        _ condition: @MainActor () -> Bool
    ) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !condition() {
            guard clock.now < deadline else {
                XCTFail("Timed out waiting for HUD state")
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    private func makeHUDFixture() throws
        -> (HUDController, NSWindow, NSScreen)
    {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(
            NSScreen.screens.first(where: {
                $0.frame.origin == .zero
            }) ?? NSScreen.main
        )
        let existingWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let hud = HUDController()
        let panel = try XCTUnwrap(
            NSApp.windows.first {
                !existingWindows.contains(ObjectIdentifier($0))
                    && $0.level == .popUpMenu
                    && $0.styleMask.contains(.borderless)
                    && $0.styleMask.contains(.nonactivatingPanel)
            }
        )
        return (hud, panel, screen)
    }
}
