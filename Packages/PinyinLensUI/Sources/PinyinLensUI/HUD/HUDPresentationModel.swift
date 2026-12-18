import Observation
import SwiftUI

/// One committed word shown as an independent floating window beside the
/// live candidate row. Cards queue up during fast typing and each fades
/// out on its own countdown once its translation is displayed. Only the
/// pure translation is shown; the Chinese source word stays off screen.
public struct HUDCommittedCard: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sourceText: String
    /// `nil` means the translation is still being completed; the card then
    /// shows a light `…` placeholder.
    public var translation: String?

    public init(
        id: UUID = UUID(),
        sourceText: String,
        translation: String?
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translation = translation
    }

    public var isPending: Bool { translation == nil }
}

@MainActor
@Observable
public final class HUDPresentationModel {
    var items: [HUDItem]
    var layoutStyle: HUDLayoutStyle
    var appearance: HUDAppearance
    var backgroundOpacity: Double
    var textOpacity: Double
    var animatesTransitions: Bool
    var showsOnlySelectedItem: Bool
    /// The source word this translation belongs to, shown as a restrained
    /// secondary anchor while the HUD lingers or completes a tail word.
    var anchoredSourceText: String?
    /// Committed-word cards queued beside the live items, oldest first.
    /// Each card renders as its own independent HUD window and keeps its
    /// own fade-out countdown in `HUDController`.
    public var committedCards: [HUDCommittedCard] = []

    /// Live items that are actually rendered: when the selected-only
    /// fallback is active, the selected item is shown by itself.
    var displayedItems: [HUDItem] {
        guard showsOnlySelectedItem else {
            return items
        }
        guard
            let selected = items.first(where: \.isSelected)
        else {
            return items
        }
        return [
            HUDItem(
                id: selected.id,
                number: selected.number,
                text: selected.text,
                isSelected: true
            )
        ]
    }

    public init(
        text: String,
        appearance: HUDAppearance,
        backgroundOpacity: Double,
        textOpacity: Double = 1,
        animatesTransitions: Bool
    ) {
        self.items = [HUDItem(id: 0, text: text)]
        self.layoutStyle = .candidateRow
        self.appearance = appearance
        self.backgroundOpacity = backgroundOpacity
        self.textOpacity = textOpacity
        self.animatesTransitions = animatesTransitions
        self.showsOnlySelectedItem = false
        self.anchoredSourceText = nil
        self.committedCards = []
    }
}

struct HUDLiveView: View {
    let model: HUDPresentationModel

    var body: some View {
        HUDItemRow(
            items: model.displayedItems,
            layoutStyle: model.layoutStyle,
            appearance: model.appearance,
            backgroundOpacity: model.backgroundOpacity,
            animatesBackground: model.animatesTransitions,
            textOpacity: model.textOpacity,
            anchoredSourceText: model.anchoredSourceText,
            committedCards: model.committedCards
        )
        .frame(
            maxWidth: .infinity,
            alignment: .leading
        )
    }
}
