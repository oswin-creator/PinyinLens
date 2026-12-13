import Foundation
import PinyinLensCore

enum CandidateTranslationPipeline {
    static let maximumTranslationCountRange = 1...9

    static func translate(
        _ candidates: [Candidate],
        selectedIndex: Int,
        selectionIsExact: Bool = true,
        mode: TranslationMode,
        target: TranslationTarget,
        configurationToken: String,
        router: SmartRouter,
        memo: TranslationMemo,
        displayOptionLimit: Int = 4,
        showsPartsOfSpeech: Bool = false,
        dictionaryPrefetchTasks: [Int: Task<TranslationResult?, Never>] = [:],
        cachedPrefetchResults: [Int: TranslationResult] = [:],
        backgroundCandidateLimit: Int? = nil,
        publishProgress: (
            @Sendable ([CandidateTranslationPresentation]) async -> Void
        )? = nil
    ) async -> [CandidateTranslationPresentation] {
        guard candidates.indices.contains(selectedIndex) else { return [] }
        var results = [TranslationResult?](
            repeating: nil,
            count: candidates.count
        )
        @Sendable func resolve(_ index: Int) async -> TranslationResult? {
            await translateCandidate(
                candidates[index], target: target, mode: mode,
                configurationToken: configurationToken, router: router,
                memo: memo, includesAlternatives: displayOptionLimit > 1,
                dictionaryPrefetch: dictionaryPrefetchTasks[index],
                cachedResult: cachedPrefetchResults[index]
            )
        }
        func presentations() -> [CandidateTranslationPresentation] {
            candidates.indices.map {
                presentation(
                    for: $0, candidates: candidates, results: results,
                    selectedIndex: selectedIndex, selectionIsExact: selectionIsExact,
                    displayOptionLimit: displayOptionLimit,
                    showsPartsOfSpeech: showsPartsOfSpeech, target: target
                )
            }
        }

        let candidate = candidates[selectedIndex]
        let key = memoKey(
            candidate: candidate, target: target, mode: mode,
            configurationToken: configurationToken,
            includesAlternatives: displayOptionLimit > 1
        )
        if let cached = cachedPrefetchResults[selectedIndex] {
            results[selectedIndex] = cached
        } else if let cached = await memo.peek(for: key) {
            results[selectedIndex] = cached
        } else {
            async let finalResult = resolve(selectedIndex)
            if target.supportsDictionaryRouting, candidate.kind != .sentence,
                mode != .dictionaryFirst, let publishProgress
            {
                let draft: TranslationResult?
                if let prefetch = dictionaryPrefetchTasks[selectedIndex] {
                    draft = await prefetch.value
                } else {
                    draft = await router.prefetchDictionary(
                        TranslationRequest(candidate: candidate, direction: key.direction)
                    )
                }
                if let draft, !Task.isCancelled {
                    results[selectedIndex] = draft
                    await publishProgress(presentations())
                }
            }
            if let result = await finalResult {
                results[selectedIndex] = result
            }
        }
        guard !Task.isCancelled else { return [] }
        if candidates.count > 1, results[selectedIndex] != nil {
            await publishProgress?(presentations())
        }
        // The selected candidate already resolved above at top priority.
        // Background pre-translation may be capped so a serial engine queue
        // (for example Apple system translation) cannot backlog the next word.
        let backgroundIndices = Self.backgroundIndices(
            candidateCount: candidates.count,
            selectedIndex: selectedIndex,
            limit: backgroundCandidateLimit
        )
        await withTaskGroup(of: (Int, TranslationResult?).self) { group in
            for index in backgroundIndices {
                group.addTask {
                    guard !Task.isCancelled else {
                        return (index, nil)
                    }
                    return (index, await resolve(index))
                }
            }
            for await (index, result) in group {
                results[index] = result
            }
        }
        return presentations()
    }

    /// Non-selected candidate indices to pre-translate in the background.
    ///
    /// `nil` keeps the historical unlimited behavior. A finite limit keeps
    /// only the candidates closest to the highlighted selection, so serial
    /// engines process at most `limit` extra requests per candidate row.
    static func backgroundIndices(
        candidateCount: Int,
        selectedIndex: Int,
        limit: Int?
    ) -> [Int] {
        guard candidateCount > 1,
            (0..<candidateCount).contains(selectedIndex)
        else { return [] }
        let others = (0..<candidateCount).filter {
            $0 != selectedIndex
        }
        guard let limit else { return others }
        guard limit > 0 else { return [] }
        return Array(
            others
                .sorted { lhs, rhs in
                    let lhsDistance = abs(lhs - selectedIndex)
                    let rhsDistance = abs(rhs - selectedIndex)
                    if lhsDistance != rhsDistance {
                        return lhsDistance < rhsDistance
                    }
                    return lhs < rhs
                }
                .prefix(limit)
        )
    }

    static func displayOptionLimit(
        for scope: CandidateTranslationScope,
        maximumTranslationCount: Int,
        target: TranslationTarget
    ) -> Int {
        guard scope == .selected else { return 1 }
        guard target.supportsMultipleMeanings else { return 1 }
        return min(
            max(
                maximumTranslationCount,
                maximumTranslationCountRange.lowerBound
            ),
            maximumTranslationCountRange.upperBound
        )
    }

    static func memoKey(
        candidate: Candidate,
        target: TranslationTarget,
        mode: TranslationMode,
        configurationToken: String,
        includesAlternatives: Bool
    ) -> TranslationMemoKey {
        TranslationMemoKey(
            text: candidate.text,
            direction: TranslationDirection(target: target),
            mode: mode,
            configuration: configurationToken,
            includesAlternatives: includesAlternatives
        )
    }

    static func taskOrder(
        candidateCount: Int,
        selectedIndex: Int
    ) -> [Int] {
        guard candidateCount > 0,
            (0..<candidateCount).contains(selectedIndex)
        else {
            return []
        }
        return [selectedIndex]
            + (0..<candidateCount).filter {
                $0 != selectedIndex
            }
    }

    private static func translateCandidate(
        _ candidate: Candidate,
        target: TranslationTarget,
        mode: TranslationMode,
        configurationToken: String,
        router: SmartRouter,
        memo: TranslationMemo,
        includesAlternatives: Bool,
        dictionaryPrefetch: Task<TranslationResult?, Never>?,
        cachedResult: TranslationResult?
    ) async -> TranslationResult? {
        guard !Task.isCancelled else { return nil }
        if let cachedResult {
            return cachedResult
        }
        let key = memoKey(
            candidate: candidate,
            target: target,
            mode: mode,
            configurationToken: configurationToken,
            includesAlternatives: includesAlternatives
        )
        let result = try? await memo.resolve(for: key) {
            let routed = try await router.route(
                TranslationRequest(
                    candidate: candidate,
                    direction: TranslationDirection(
                        target: target
                    )
                ),
                mode: mode,
                includesAlternatives: includesAlternatives,
                dictionaryPrefetch: dictionaryPrefetch
            )
            return includesAlternatives ? routed : routed?.primaryOnly
        }
        return Task.isCancelled ? nil : result
    }

    private static func presentation(
        for index: Int,
        candidates: [Candidate],
        results: [TranslationResult?],
        selectedIndex: Int,
        selectionIsExact: Bool,
        displayOptionLimit: Int,
        showsPartsOfSpeech: Bool,
        target: TranslationTarget
    ) -> CandidateTranslationPresentation {
        let result = results[index].flatMap {
            presentationResult(
                for: candidates[index],
                result: $0,
                displayOptionLimit: displayOptionLimit,
                target: target
            )
        }
        let translation: String? = result.flatMap { result -> String? in
            let text =
                displayOptionLimit <= 1
                ? result.text
                : result.displayText
            return text.isEmpty ? nil : text
        }
        let insertionOptions =
            displayOptionLimit > 1
            ? Array(result?.options.prefix(displayOptionLimit) ?? [])
                .map(\.text)
            : []
        let displayOptions =
            showsPartsOfSpeech && target.supportsPartsOfSpeech
            ? Array(
                result?.options.prefix(displayOptionLimit) ?? []
            ).map {
                CandidateTranslationOptionPresentation(
                    text: $0.text,
                    partsOfSpeech: $0.partsOfSpeech
                )
            }
            : []
        return CandidateTranslationPresentation(
            index: index,
            candidateText: candidates[index].text,
            translation: translation,
            insertionOptions: insertionOptions,
            displayOptions: displayOptions,
            isSelected:
                selectionIsExact
                && index == selectedIndex
        )
    }

    private static func presentationResult(
        for candidate: Candidate,
        result: TranslationResult,
        displayOptionLimit: Int,
        target: TranslationTarget
    ) -> TranslationResult? {
        let conciseOptions: [TranslationOption]
        if displayOptionLimit > 1, candidate.text.count <= 4 {
            conciseOptions = result.options.filter {
                isConciseOption($0.text)
            }
        } else {
            conciseOptions = result.options
        }
        let filtered =
            conciseOptions.count >= 2
            ? TranslationResult(options: conciseOptions)
            : result
        return isDisplayable(filtered, target: target)
            ? filtered
            : nil
    }

    private static func isConciseOption(_ text: String) -> Bool {
        text.count <= 48
            && text.split(whereSeparator: \.isWhitespace).count <= 8
    }

    private static func isDisplayable(
        _ result: TranslationResult,
        target: TranslationTarget
    ) -> Bool {
        TranslationTextPolicy.isDisplayable(
            result.displayText,
            target: target
        )
    }
}
