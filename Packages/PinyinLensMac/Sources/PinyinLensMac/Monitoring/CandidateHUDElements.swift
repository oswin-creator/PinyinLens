import Foundation
import PinyinLensCore

/// One displayable element of the live HUD row, derived from candidate
/// translations. Failed or empty translations never produce an element:
/// the HUD stays hidden instead of showing an ugly numbered `…`
/// placeholder capsule (the reported `1 ...` artifact).
public struct CandidateHUDElement: Sendable, Equatable {
    public let id: Int
    public let number: Int
    public let text: String
    public let partsOfSpeech: [PartOfSpeech]
    public let isSelected: Bool

    public init(
        id: Int,
        number: Int,
        text: String,
        partsOfSpeech: [PartOfSpeech] = [],
        isSelected: Bool = false
    ) {
        self.id = id
        self.number = number
        self.text = text
        self.partsOfSpeech = PartOfSpeech.normalized(partsOfSpeech)
        self.isSelected = isSelected
    }
}

/// Maps candidate translations to the displayable HUD elements for a
/// given scope.
///
/// Placeholder policy: a candidate whose translation failed or is empty
/// contributes nothing. When no candidate has a valid translation the
/// result is empty, so the caller can keep the HUD hidden (or leave only
/// already-committed cards on screen) instead of rendering `1 ...`.
public enum CandidateHUDElementMapper {
    public static func elements(
        from translations: [CandidateTranslationPresentation],
        scope: CandidateTranslationScope
    ) -> [CandidateHUDElement] {
        switch scope {
        case .selected:
            guard
                let selected =
                    translations.first(where: \.isSelected)
                    ?? translations.first
            else {
                return []
            }
            if !selected.displayOptions.isEmpty {
                return selected.displayOptions.enumerated().map {
                    index, option in
                    CandidateHUDElement(
                        id: index,
                        number: index + 1,
                        text: option.text,
                        partsOfSpeech: option.partsOfSpeech,
                        isSelected: false
                    )
                }
            }
            guard
                let translation = selected.translation,
                !translation.isEmpty
            else {
                // A failed translation must never become a `…`
                // placeholder capsule on screen.
                return []
            }
            let texts =
                selected.insertionOptions.isEmpty
                ? [translation]
                : selected.insertionOptions
            return texts.enumerated().map { index, text in
                CandidateHUDElement(
                    id: index,
                    number: index + 1,
                    text: text,
                    isSelected: false
                )
            }
        case .row:
            return translations.compactMap { item in
                guard
                    let translation = item.translation,
                    !translation.isEmpty
                else {
                    return nil
                }
                return CandidateHUDElement(
                    id: item.index,
                    number: item.index + 1,
                    text: translation,
                    isSelected: item.isSelected
                )
            }
        }
    }
}