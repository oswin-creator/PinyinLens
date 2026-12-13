import Foundation

/// Pure diff extractor that recovers the word actually committed on screen.
///
/// During a candidate session the monitoring loop snapshots a small
/// "text before caret" reference when the session starts. When the session
/// ends (space commit, candidate bar close, or composition end) a second
/// snapshot is taken and diffed against the first one. The appended fragment
/// is the word the input method actually committed — even when candidate
/// polling only ever observed part of it (for example the first half of a
/// fast-typed word).
///
/// The rules are intentionally pure so they can be unit-tested exhaustively:
///
/// - When the host does not expose readable AX text (`before == nil` or
///   `after == nil`), the extractor degrades gracefully to the last observed
///   highlighted candidate (`fallbackCandidate`).
/// - When both snapshots are readable and nothing was appended before the
///   caret, the user pressed Esc or deleted text: there is no committed
///   word (`nil`). Caret locations are advisory; text length is the
///   authoritative growth signal.
/// - When the text grew, the appended fragment is extracted, whitespace is
///   trimmed, and pure-punctuation / pure-ASCII / paste-like fragments
///   (longer than `maximumFragmentLength` characters) are filtered out. The
///   longest contiguous run of CJK Unified Ideographs is returned.
enum CommittedTextExtractor {
    /// Fragments longer than this are treated as pastes and filtered out.
    static let maximumFragmentLength = 16

    static func extractCommittedText(
        before: String?,
        beforeLocation: Int?,
        after: String?,
        afterLocation: Int?,
        fallbackCandidate: String?
    ) -> String? {
        // The host does not support reading AX text (or exposes only an
        // always-empty string, common in Electron/browser rich editors):
        // degrade gracefully to the last observed highlighted candidate.
        guard let before, let after, !(before.isEmpty && after.isEmpty) else {
            return normalizedFallbackCandidate(fallbackCandidate)
        }
        guard let fragment = committedFragment(
            before: before,
            after: after
        ) else {
            return nil
        }
        let trimmed =
            fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Filter out paste-like oversized fragments.
        guard trimmed.count <= maximumFragmentLength else { return nil }
        return longestChineseWord(in: trimmed)
    }

    /// True when both snapshots are readable and the text before the caret
    /// provably did not gain any newly committed characters (identical text,
    /// pure deletion, or Esc clearing marked pinyin).
    static func confirmsNoCommit(
        before: String?,
        beforeLocation: Int?,
        after: String?,
        afterLocation: Int?
    ) -> Bool {
        _ = beforeLocation
        _ = afterLocation
        guard let before, let after, !(before.isEmpty && after.isEmpty) else {
            return false
        }
        if before == after {
            return true
        }
        // Pure deletion or Esc clearing marked text leaves `after` as a
        // prefix of `before` (no newly introduced suffix).
        if before.hasPrefix(after) {
            return true
        }
        return committedFragment(before: before, after: after) == nil
    }

    /// Extracts the newly committed suffix when `before` transitions to
    /// `after`. Handles three real-world IME patterns:
    /// 1. Plain append (`"今天"` → `"今天学习"`).
    /// 2. Full sliding-window shift (32-char window stays length 32,
    ///    `before[shift...]` matches the prefix of `after`).
    /// 3. Marked-pinyin replacement where the pinyin string is longer than
    ///    the committed Chinese word (`"今天ni'jue'de"` → `"今天你觉得"`).
    private static func committedFragment(
        before: String,
        after: String
    ) -> String? {
        guard before != after, !after.isEmpty else { return nil }
        // Pure deletion / Esc clearing marked pinyin never produces a commit.
        if before.hasPrefix(after) {
            return nil
        }
        if let appended = appendedFragment(before: before, after: after),
            !appended.isEmpty
        {
            return appended
        }
        // Marked-text replacement: strip the longest common prefix and keep
        // the newly introduced suffix in `after` when it introduces Chinese
        // characters (e.g. `"今天ni'jue'de"` → `"今天你觉得"`).
        let beforeChars = Array(before)
        let afterChars = Array(after)
        var commonPrefixCount = 0
        let minLength = min(beforeChars.count, afterChars.count)
        while commonPrefixCount < minLength,
            beforeChars[commonPrefixCount] == afterChars[commonPrefixCount]
        {
            commonPrefixCount += 1
        }
        let beforeSuffix = String(beforeChars[commonPrefixCount...])
        let afterSuffix = String(afterChars[commonPrefixCount...])
        // Only treat a suffix replacement as a commit when `beforeSuffix`
        // contained marked pinyin/ASCII characters being replaced by Chinese.
        guard beforeSuffix.contains(where: { $0.isASCII && ($0.isLetter || $0 == "'") }),
            !afterSuffix.isEmpty,
            longestChineseWord(in: afterSuffix) != nil
        else {
            return nil
        }
        return afterSuffix
    }

    /// Returns the fragment that `before` gained to become `after`.
    ///
    /// The two snapshots are windows over the same document, so the windows
    /// may overlap partially: `after` equals `before` shifted forward plus
    /// the appended word. The smallest shift `s` for which `before[s...]`
    /// is a prefix of `after` is used; the remainder of `after` is the
    /// appended fragment. In the common untruncated case `s == 0` and
    /// `after` simply starts with `before`.
    private static func appendedFragment(
        before: String,
        after: String
    ) -> String? {
        let beforeCharacters = Array(before)
        let afterCharacters = Array(after)
        guard !afterCharacters.isEmpty else { return nil }
        let startShift = beforeCharacters.count >= afterCharacters.count
            ? (beforeCharacters.count - afterCharacters.count) + 1
            : 0
        let maximumShift = beforeCharacters.count
        guard startShift <= maximumShift else { return nil }
        for shift in startShift...maximumShift {
            let tail = beforeCharacters[shift...]
            // Require a meaningful overlap when shifting past index 0 so we
            // don't mistake a short same-length replacement for a window shift.
            if shift > 0, tail.count < min(2, beforeCharacters.count) {
                continue
            }
            if afterCharacters.starts(with: tail),
                tail.count < afterCharacters.count
            {
                return String(afterCharacters[tail.count...])
            }
        }
        return nil
    }

    /// Returns the longest contiguous run of CJK Unified Ideographs
    /// (U+4E00–U+9FFF) inside `text`, or `nil` when the fragment contains
    /// no Chinese characters (pure punctuation, pure ASCII, digits, …).
    private static func longestChineseWord(in text: String) -> String? {
        var longest = ""
        var current = ""
        for character in text {
            if isCJKUnifiedIdeograph(character) {
                current.append(character)
            } else if !current.isEmpty {
                if current.count > longest.count {
                    longest = current
                }
                current = ""
            }
        }
        if current.count > longest.count {
            longest = current
        }
        return longest.isEmpty ? nil : longest
    }

    private static func isCJKUnifiedIdeograph(
        _ character: Character
    ) -> Bool {
        // A single-scalar CJK character; multi-scalar grapheme clusters
        // (emoji flags, families, …) are never Chinese ideographs.
        guard character.unicodeScalars.count == 1,
            let scalar = character.unicodeScalars.first
        else {
            return false
        }
        return (0x4E00...0x9FFF).contains(Int(scalar.value))
    }

    private static func normalizedFallbackCandidate(
        _ candidate: String?
    ) -> String? {
        guard let candidate else { return nil }
        let trimmed =
            candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
