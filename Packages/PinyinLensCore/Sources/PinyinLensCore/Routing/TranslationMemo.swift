import Foundation

public struct TranslationMemoKey: Hashable, Sendable {
    public let text: String
    public let direction: TranslationDirection
    public let mode: TranslationMode
    public let configuration: String
    public let includesAlternatives: Bool

    public init(
        text: String,
        direction: TranslationDirection,
        mode: TranslationMode,
        configuration: String,
        includesAlternatives: Bool = true
    ) {
        self.text = text
            .precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.direction = direction
        self.mode = mode
        self.configuration = configuration
        self.includesAlternatives = includesAlternatives
    }
}

private struct LRUCache<Key: Hashable, Value> {
    private struct Node {
        let key: Key
        let value: Value
        let cost: Int
        var previous: Key?
        var next: Key?
    }

    private let capacity: Int
    private let maximumCost: Int
    private var nodes: [Key: Node] = [:]
    private var oldest: Key?
    private var newest: Key?
    private var totalCost = 0
    private(set) var evictionCount = 0

    init(capacity: Int, maximumCost: Int) {
        self.capacity = max(0, capacity)
        self.maximumCost = max(0, maximumCost)
    }

    var count: Int { nodes.count }
    var estimatedBytes: Int { totalCost }

    mutating func value(for key: Key) -> Value? {
        guard let value = nodes[key]?.value else { return nil }
        moveToNewest(key)
        return value
    }

    @discardableResult
    mutating func insert(
        _ value: Value,
        for key: Key,
        cost: Int
    ) -> Bool {
        guard capacity > 0,
            maximumCost > 0,
            cost > 0,
            cost <= maximumCost
        else {
            return false
        }
        if nodes[key] != nil {
            remove(key)
        }

        let node = Node(
            key: key,
            value: value,
            cost: cost,
            previous: newest,
            next: nil
        )
        nodes[key] = node
        if let newest {
            nodes[newest]?.next = key
        } else {
            oldest = key
        }
        newest = key
        totalCost += cost

        while nodes.count > capacity || totalCost > maximumCost {
            guard let evicted = oldest else { break }
            remove(evicted)
            evictionCount += 1
        }
        return nodes[key] != nil
    }

    @discardableResult
    mutating func remove(_ key: Key) -> Value? {
        guard let node = nodes.removeValue(forKey: key) else {
            return nil
        }
        if let previous = node.previous {
            nodes[previous]?.next = node.next
        } else {
            oldest = node.next
        }
        if let next = node.next {
            nodes[next]?.previous = node.previous
        } else {
            newest = node.previous
        }
        totalCost -= node.cost
        return node.value
    }

    mutating func removeAll() {
        nodes.removeAll(keepingCapacity: false)
        oldest = nil
        newest = nil
        totalCost = 0
        evictionCount = 0
    }

    private mutating func moveToNewest(_ key: Key) {
        guard newest != key,
            let node = nodes[key]
        else {
            return
        }
        if let previous = node.previous {
            nodes[previous]?.next = node.next
        } else {
            oldest = node.next
        }
        if let next = node.next {
            nodes[next]?.previous = node.previous
        } else {
            newest = node.previous
        }

        let previousNewest = newest
        nodes[key]?.previous = previousNewest
        nodes[key]?.next = nil
        if let previousNewest {
            nodes[previousNewest]?.next = key
        }
        newest = key
        if oldest == nil {
            oldest = key
        }
    }
}

public struct TranslationMemoStatistics: Sendable, Equatable {
    public let entries: Int
    public let estimatedBytes: Int
    public let maximumEntries: Int
    public let maximumEstimatedBytes: Int
    public let hits: Int
    public let misses: Int
    public let inFlightHits: Int
    public let insertions: Int
    public let evictions: Int
    public let rejectedEntries: Int
}

struct PersistedTranslationEntry: Sendable, Codable {
    let text: String
    let source: String
    let target: String
    let mode: String
    let configuration: String
    let includesAlternatives: Bool
    let translation: String
}

struct PersistedTranslationCacheFile: Sendable, Codable {
    var version: Int = 1
    var entries: [PersistedTranslationEntry] = []
}

/// Exact-result translation memoization with request coalescing and an
/// optional, debounced plain-text disk cache so frequent words survive
/// restarts. Passing `nil` for `diskCacheURL` disables disk I/O entirely,
/// which keeps test environments clean.
public actor TranslationMemo {
    private final class WaiterLatch: @unchecked Sendable {
        private let lock = NSLock()
        private var didDetach = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !didDetach else { return false }
            didDetach = true
            return true
        }
    }

    private struct InFlightRequest {
        let id: UUID
        let task: Task<TranslationResult?, Error>
        var waiterCount: Int
    }

    /// Maximum number of plain-text entries kept on disk.
    public static let diskCacheMaximumEntries = 4_096

    /// Default on-disk location: `~/Library/Application Support/PinyinLens/
    /// translation-cache-v1.json`.
    public static var defaultDiskCacheFileURL: URL? {
        guard let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        return support
            .appending(path: "PinyinLens", directoryHint: .isDirectory)
            .appending(path: "translation-cache-v1.json")
    }

    private let capacity: Int
    private let maximumCost: Int
    private let diskCacheURL: URL?
    private let diskSaveDebounce: Duration
    private var cache: LRUCache<TranslationMemoKey, TranslationResult>
    private var inFlight: [TranslationMemoKey: InFlightRequest] = [:]
    private var hitCount = 0
    private var missCount = 0
    private var inFlightHitCount = 0
    private var insertionCount = 0
    private var rejectedEntryCount = 0
    private var diskEntries: [String: PersistedTranslationEntry] = [:]
    private var diskEntryOrder: [String] = []
    private var diskSaveTask: Task<Void, Never>?
    private var diskLoadCompleted = false

    public init(
        capacity: Int = 2_048,
        maximumCost: Int = 16 * 1_024 * 1_024,
        diskCacheURL: URL? = TranslationMemo.defaultDiskCacheFileURL,
        diskSaveDebounce: Duration = .seconds(2)
    ) {
        let capacity = max(0, capacity)
        let maximumCost = max(0, maximumCost)
        self.capacity = capacity
        self.maximumCost = maximumCost
        self.diskCacheURL = diskCacheURL
        self.diskSaveDebounce = diskSaveDebounce
        self.cache = LRUCache(
            capacity: capacity,
            maximumCost: maximumCost
        )
        if diskCacheURL != nil {
            Task { [weak self] in
                await self?.loadPersistedEntries()
            }
        }
    }

    public func resolve(
        for key: TranslationMemoKey,
        operation: @escaping @Sendable () async throws -> TranslationResult?
    ) async throws -> TranslationResult? {
        try Task.checkCancellation()
        guard !key.text.isEmpty else {
            return try await operation()
        }
        if let result = cache.value(for: key) {
            hitCount += 1
            return result
        }
        if var request = inFlight[key] {
            inFlightHitCount += 1
            request.waiterCount += 1
            inFlight[key] = request
            return try await waitForTask(request, key: key)
        }

        missCount += 1
        let task = Task.detached(priority: .userInitiated) {
            try await operation()
        }
        let request = InFlightRequest(id: UUID(), task: task, waiterCount: 1)
        inFlight[key] = request

        let result = try await waitForTask(request, key: key)
        try Task.checkCancellation()
        if let result,
            !result.displayText.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty,
            cache.value(for: key) == nil
        {
            store(result, for: key)
        }
        return result
    }

    public func peek(for key: TranslationMemoKey) -> TranslationResult? {
        if let result = cache.value(for: key) {
            hitCount += 1
            return result
        }
        return nil
    }

    public func statistics() -> TranslationMemoStatistics {
        TranslationMemoStatistics(
            entries: cache.count,
            estimatedBytes: cache.estimatedBytes,
            maximumEntries: capacity,
            maximumEstimatedBytes: maximumCost,
            hits: hitCount,
            misses: missCount,
            inFlightHits: inFlightHitCount,
            insertions: insertionCount,
            evictions: cache.evictionCount,
            rejectedEntries: rejectedEntryCount
        )
    }

    public func clear() {
        cache.removeAll()
        for request in inFlight.values {
            request.task.cancel()
        }
        inFlight.removeAll()
        hitCount = 0
        missCount = 0
        inFlightHitCount = 0
        insertionCount = 0
        rejectedEntryCount = 0
        clearDiskCacheSynchronously()
    }

    private func clearDiskCacheSynchronously() {
        diskEntries.removeAll()
        diskEntryOrder.removeAll()
        diskSaveTask?.cancel()
        diskSaveTask = nil
        guard let diskCacheURL else { return }
        try? FileManager.default.removeItem(at: diskCacheURL)
    }

    /// Records a plain-text entry for disk persistence and schedules the
    /// debounced save. Only `key + translation + configurationToken` data is
    /// written; alternatives and other rich payloads stay memory-only.
    private func recordPersistedEntry(
        _ result: TranslationResult,
        for key: TranslationMemoKey
    ) {
        guard diskCacheURL != nil else { return }
        let translation = result.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translation.isEmpty else { return }
        let identifier = Self.diskEntryIdentifier(for: key)
        if diskEntries[identifier] == nil {
            diskEntryOrder.append(identifier)
        }
        diskEntries[identifier] = PersistedTranslationEntry(
            text: key.text,
            source: key.direction.source.rawValue,
            target: key.direction.target.rawValue,
            mode: key.mode.rawValue,
            configuration: key.configuration,
            includesAlternatives: key.includesAlternatives,
            translation: translation
        )
        while diskEntryOrder.count > Self.diskCacheMaximumEntries {
            let oldest = diskEntryOrder.removeFirst()
            diskEntries.removeValue(forKey: oldest)
        }
        scheduleDiskSave()
    }

    private func scheduleDiskSave() {
        guard diskCacheURL != nil else { return }
        let debounce = diskSaveDebounce
        diskSaveTask?.cancel()
        diskSaveTask = Task { [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            await self?.flushDiskCache()
        }
    }

    private func flushDiskCache() {
        guard let diskCacheURL, !Task.isCancelled else { return }
        diskSaveTask = nil
        let entries = diskEntryOrder.compactMap {
            diskEntries[$0]
        }
        let file = PersistedTranslationCacheFile(
            version: 1,
            entries: entries
        )
        guard let data = try? JSONEncoder().encode(file) else { return }
        let directory = diskCacheURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try data.write(to: diskCacheURL, options: [.atomic])
        } catch {
            // Disk persistence is best-effort; memory caching keeps working.
        }
    }

    private func loadPersistedEntries() {
        guard let diskCacheURL, !diskLoadCompleted else { return }
        diskLoadCompleted = true
        guard let data = try? Data(contentsOf: diskCacheURL),
            let file = try? JSONDecoder().decode(
                PersistedTranslationCacheFile.self,
                from: data
            )
        else { return }
        // Restore newest-first so LRU eviction keeps the most recent words.
        for entry in file.entries.reversed() {
            guard let key = Self.memoKey(for: entry) else { continue }
            let result = TranslationResult(text: entry.translation)
            guard !result.text.isEmpty else { continue }
            let identifier = Self.diskEntryIdentifier(for: key)
            if diskEntries[identifier] == nil {
                diskEntryOrder.append(identifier)
            }
            diskEntries[identifier] = entry
            let cost = Self.estimatedCost(for: key, result: result)
            guard cost <= maximumCost else { continue }
            _ = cache.insert(result, for: key, cost: cost)
        }
    }

    private static func diskEntryIdentifier(
        for key: TranslationMemoKey
    ) -> String {
        [
            key.text,
            key.direction.source.rawValue,
            key.direction.target.rawValue,
            key.mode.rawValue,
            key.configuration,
            key.includesAlternatives ? "1" : "0",
        ].joined(separator: "\u{1F}")
    }

    private static func memoKey(
        for entry: PersistedTranslationEntry
    ) -> TranslationMemoKey? {
        guard let source = TranslationSourceLanguage(
            rawValue: entry.source
        ), let target = TranslationTarget(rawValue: entry.target)
        else { return nil }
        return TranslationMemoKey(
            text: entry.text,
            direction: TranslationDirection(
                source: source,
                target: target
            ),
            mode: TranslationMode(rawValue: entry.mode) ?? .dictionaryFirst,
            configuration: entry.configuration,
            includesAlternatives: entry.includesAlternatives
        )
    }

    private func waitForTask(
        _ request: InFlightRequest,
        key: TranslationMemoKey
    ) async throws -> TranslationResult? {
        let latch = WaiterLatch()
        do {
            let result = try await withTaskCancellationHandler {
                try await request.task.value
            } onCancel: {
                Task {
                    await self.detachWaiter(for: key, requestID: request.id, latch: latch)
                }
            }
            detachWaiter(for: key, requestID: request.id, latch: latch)
            return result
        } catch {
            detachWaiter(for: key, requestID: request.id, latch: latch)
            throw error
        }
    }

    private func detachWaiter(
        for key: TranslationMemoKey,
        requestID: UUID,
        latch: WaiterLatch
    ) {
        guard latch.claim() else { return }
        guard var request = inFlight[key], request.id == requestID else { return }
        request.waiterCount -= 1
        if request.waiterCount <= 0 {
            request.task.cancel()
            inFlight[key] = nil
        } else {
            inFlight[key] = request
        }
    }

    private func store(
        _ result: TranslationResult,
        for key: TranslationMemoKey
    ) {
        let cost = Self.estimatedCost(for: key, result: result)
        guard cost <= maximumCost else {
            rejectedEntryCount += 1
            return
        }
        if cache.insert(result, for: key, cost: cost) {
            insertionCount += 1
            recordPersistedEntry(result, for: key)
        } else {
            rejectedEntryCount += 1
        }
    }

    private static func estimatedCost(
        for key: TranslationMemoKey,
        result: TranslationResult
    ) -> Int {
        let keyBytes =
            key.text.utf8.count
            + key.configuration.utf8.count
            + 96
        let optionBytes = result.options.reduce(0) { partial, option in
            partial
                + option.text.utf8.count
                + option.partsOfSpeech.reduce(0) {
                    $0 + $1.abbreviation.utf8.count
                }
                + 32
        }
        return keyBytes + optionBytes
    }
}
