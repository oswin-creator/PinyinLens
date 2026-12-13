import Foundation
import os
import XCTest

@testable import PinyinLensCore

// MARK: - Fakes

private final class FakeCustomKeyStore: CustomTranslationKeyWriting,
    Sendable
{
    private struct State {
        var written: [String: String] = [:]
        var readCount = 0
        var readError: (any Error)?
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    func write(_ key: String, for endpoint: String) throws {
        state.withLock { $0.written[endpoint] = key }
    }

    func read(for endpoint: String) throws -> String {
        try state.withLock {
            $0.readCount += 1
            if let readError = $0.readError {
                throw readError
            }
            return $0.written[endpoint] ?? "stored-key"
        }
    }

    func failReads(with error: any Error) {
        state.withLock { $0.readError = error }
    }

    var writtenKeys: [String: String] {
        state.withLock { $0.written }
    }

    var readCount: Int {
        state.withLock { $0.readCount }
    }
}

private func makeLineStream(
    _ lines: [String]
) -> AsyncThrowingStream<String, any Error> {
    AsyncThrowingStream { continuation in
        for line in lines {
            continuation.yield(line)
        }
        continuation.finish()
    }
}

private let testEndpoint = URL(
    string: "https://translate.example.com/v1/chat/completions"
)!

// MARK: - Key cache

final class CustomTranslationKeyCacheTests: XCTestCase {
    func testStoresReadsAndRemovesPerEndpoint() {
        let cache = CustomTranslationKeyCache()
        cache.store("key-a", for: "https://a.example")
        cache.store("key-b", for: "https://b.example")

        XCTAssertEqual(cache.key(for: "https://a.example"), "key-a")
        XCTAssertEqual(cache.key(for: "https://b.example"), "key-b")
        XCTAssertNil(cache.key(for: "https://c.example"))
        XCTAssertEqual(cache.count, 2)

        cache.remove(for: "https://a.example")
        XCTAssertNil(cache.key(for: "https://a.example"))
        XCTAssertEqual(cache.count, 1)
    }

    func testStoreOverwritesPreviousKey() {
        let cache = CustomTranslationKeyCache()
        cache.store("old", for: "https://a.example")
        cache.store("new", for: "https://a.example")
        XCTAssertEqual(cache.key(for: "https://a.example"), "new")
        XCTAssertEqual(cache.count, 1)
    }

    func testConcurrentAccessStaysConsistent() async throws {
        let cache = CustomTranslationKeyCache()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for index in 0..<200 {
                        let endpoint = "https://worker-\(worker).example"
                        cache.store("\(worker)-\(index)", for: endpoint)
                        _ = cache.key(for: endpoint)
                    }
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(cache.count, 8)
        for worker in 0..<8 {
            XCTAssertEqual(
                cache.key(for: "https://worker-\(worker).example"),
                "\(worker)-199"
            )
        }
    }
}

// MARK: - Settings key caching

final class CustomTranslationSettingsKeyCacheTests: XCTestCase {
    private func makeSettings(
        keyStore: any CustomTranslationKeyWriting,
        cache: CustomTranslationKeyCache
    ) -> CustomTranslationSettings {
        CustomTranslationSettings(
            endpoint: testEndpoint,
            model: "test-model",
            keyStore: keyStore,
            keyCache: cache
        )
    }

    func testSaveKeyWritesKeychainAndRefreshesCache() throws {
        let keyStore = FakeCustomKeyStore()
        let cache = CustomTranslationKeyCache()
        let settings = makeSettings(
            keyStore: keyStore,
            cache: cache
        )

        try settings.saveKey("  secret-key  ")

        XCTAssertEqual(
            keyStore.writtenKeys[testEndpoint.absoluteString],
            "secret-key"
        )
        XCTAssertEqual(
            cache.key(for: testEndpoint.absoluteString),
            "secret-key"
        )
    }

    func testSaveKeyRejectsEmptyAndMultilineValues() {
        let keyStore = FakeCustomKeyStore()
        let settings = makeSettings(
            keyStore: keyStore,
            cache: CustomTranslationKeyCache()
        )
        XCTAssertThrowsError(try settings.saveKey("   ")) { error in
            guard case OnlineTranslationError.missingKey = error
            else {
                return XCTFail("Expected missingKey, got \(error)")
            }
        }
        XCTAssertThrowsError(
            try settings.saveKey("first\nsecond")
        ) { error in
            guard case OnlineTranslationError.missingKey = error
            else {
                return XCTFail("Expected missingKey, got \(error)")
            }
        }
        XCTAssertTrue(keyStore.writtenKeys.isEmpty)
    }

    func testReadKeyCacheHitSkipsKeychain() throws {
        let keyStore = FakeCustomKeyStore()
        let cache = CustomTranslationKeyCache()
        cache.store("cached-key", for: testEndpoint.absoluteString)
        let settings = makeSettings(
            keyStore: keyStore,
            cache: cache
        )

        let key = try settings.readKey()

        XCTAssertEqual(key, "cached-key")
        XCTAssertEqual(keyStore.readCount, 0)
    }

    func testReadKeyMissReadsKeychainThenCaches() throws {
        let keyStore = FakeCustomKeyStore()
        let cache = CustomTranslationKeyCache()
        let settings = makeSettings(
            keyStore: keyStore,
            cache: cache
        )

        let first = try settings.readKey()
        let second = try settings.readKey()

        XCTAssertEqual(first, "stored-key")
        XCTAssertEqual(second, "stored-key")
        XCTAssertEqual(keyStore.readCount, 1)
        XCTAssertEqual(
            cache.key(for: testEndpoint.absoluteString),
            "stored-key"
        )
    }

    func testReadKeyPropagatesKeychainError() {
        let keyStore = FakeCustomKeyStore()
        keyStore.failReads(with: OnlineTranslationError.missingKey)
        let settings = makeSettings(
            keyStore: keyStore,
            cache: CustomTranslationKeyCache()
        )
        XCTAssertThrowsError(try settings.readKey()) { error in
            guard case OnlineTranslationError.missingKey = error
            else {
                return XCTFail("Expected missingKey, got \(error)")
            }
        }
    }

    func testCacheIsSharedAcrossInstancesPerEndpoint() throws {
        let cache = CustomTranslationKeyCache()
        let firstStore = FakeCustomKeyStore()
        let secondStore = FakeCustomKeyStore()
        let first = makeSettings(
            keyStore: firstStore,
            cache: cache
        )
        let second = makeSettings(
            keyStore: secondStore,
            cache: cache
        )

        try first.saveKey("shared-key")
        let key = try second.readKey()

        XCTAssertEqual(key, "shared-key")
        XCTAssertEqual(secondStore.readCount, 0)
    }
}

// MARK: - SSE streaming and JSON fallback

final class OnlineTranslationStreamingTests: XCTestCase {
    func testDecodeStreamingDeltaExtractsContent() {
        let payload = """
            {"choices":[{"delta":{"content":"hello"}}]}
            """
        XCTAssertEqual(
            OnlineTranslationEngine.decodeStreamingDelta(
                from: payload
            ),
            "hello"
        )
    }

    func testDecodeStreamingDeltaHandlesEmptyAndInvalidChunks() {
        XCTAssertNil(
            OnlineTranslationEngine.decodeStreamingDelta(
                from: "{\"choices\":[{\"delta\":{\"content\":null}}]}"
            )
        )
        XCTAssertNil(
            OnlineTranslationEngine.decodeStreamingDelta(
                from: "not json"
            )
        )
        XCTAssertNil(
            OnlineTranslationEngine.decodeStreamingDelta(from: "")
        )
    }

    func testCollectStreamingTranslationAccumulatesDeltas() async throws {
        let lines = [
            "data: {\"choices\":[{\"delta\":{\"content\":\"he\"}}]}",
            ": keep-alive comment",
            "event: message",
            "data: {\"choices\":[{\"delta\":{\"content\":\"llo\"}}]}",
            "data: [DONE]",
            "data: {\"choices\":[{\"delta\":{\"content\":\"ignored\"}}]}",
        ]
        let translation =
            try await OnlineTranslationEngine
            .collectStreamingTranslation(
                lines: makeLineStream(lines)
            )
        XCTAssertEqual(translation, "hello")
    }

    func testCollectStreamingTranslationStopsAtDone() async throws {
        let lines = [
            "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}",
            "data: [DONE]",
        ]
        let translation =
            try await OnlineTranslationEngine
            .collectStreamingTranslation(
                lines: makeLineStream(lines)
            )
        XCTAssertEqual(translation, "你好")
    }

    func testCollectStreamingTranslationEarlyExitOnCompletedLine() async throws {
        // A newline after non-empty accumulated content means the first
        // complete translation line arrived; later deltas must be ignored so
        // the tail latency stays low.
        let lines = [
            "data: {\"choices\":[{\"delta\":{\"content\":\"first line\\n\"}}]}",
            "data: {\"choices\":[{\"delta\":{\"content\":\"second line\"}}]}",
            "data: [DONE]",
        ]
        let translation =
            try await OnlineTranslationEngine
            .collectStreamingTranslation(
                lines: makeLineStream(lines)
            )
        XCTAssertEqual(translation, "first line\n")
    }

    func testCollectStreamingTranslationIgnoresEmptyStream() async throws {
        let translation =
            try await OnlineTranslationEngine
            .collectStreamingTranslation(
                lines: makeLineStream(
                    [
                        "data: {\"choices\":[{\"delta\":{\"content\":null}}]}",
                        "data: [DONE]",
                    ]
                )
            )
        XCTAssertNil(translation)
    }

    func testDecodeChatTranslationParsesPlainJSONFallback() throws {
        let data = Data(
            """
            {"choices":[{"message":{"content":"fallback translation"}}]}
            """.utf8
        )
        XCTAssertEqual(
            try OnlineTranslationEngine.decodeChatTranslation(
                from: data
            ),
            "fallback translation"
        )
    }

    func testDecodeChatTranslationToleratesMissingContent() throws {
        let data = Data(
            """
            {"choices":[{"message":{"content":null}}]}
            """.utf8
        )
        XCTAssertNil(
            try OnlineTranslationEngine.decodeChatTranslation(
                from: data
            )
        )
    }
}

// MARK: - Request shaping and session configuration

final class OnlineTranslationRequestTests: XCTestCase {
    func testChatPayloadRequestsStreamingWithTightLimits() throws {
        let payload = OnlineTranslationEngine.chatCompletionPayload(
            target: .english,
            text: "你好",
            model: "test-model",
            isIndex: false
        )

        XCTAssertEqual(payload["stream"] as? Bool, true)
        XCTAssertEqual(
            payload["max_tokens"] as? Int,
            OnlineTranslationEngine.chatMaxTokens
        )
        XCTAssertEqual(
            OnlineTranslationEngine.chatMaxTokens,
            64
        )
        let messages = payload["messages"] as? [[String: Any]]
        XCTAssertEqual(messages?.count, 2)
        XCTAssertEqual(messages?[0]["role"] as? String, "system")
        XCTAssertEqual(messages?[1]["role"] as? String, "user")
        XCTAssertEqual(messages?[1]["content"] as? String, "你好")
        XCTAssertNil(payload["chat_template_kwargs"])
    }

    func testIndexPayloadDisablesThinking() throws {
        let payload = OnlineTranslationEngine.chatCompletionPayload(
            target: .japanese,
            text: "谢谢",
            model: "Index-Translate-35B-A3B",
            isIndex: true
        )
        let kwargs = payload["chat_template_kwargs"]
            as? [String: Bool]
        XCTAssertEqual(kwargs?["enable_thinking"], false)
    }

    func testSharedSessionConfigurationReusesConnections() {
        let configuration =
            OnlineTranslationEngine.makeSharedSessionConfiguration()
        XCTAssertEqual(
            configuration.httpMaximumConnectionsPerHost,
            6
        )
        XCTAssertEqual(
            configuration.waitsForConnectivity,
            false
        )
    }

    func testProviderTimeoutsAreCompact() {
        XCTAssertEqual(
            OnlineTranslationEngine.googleRequestTimeout,
            5
        )
        XCTAssertEqual(
            OnlineTranslationEngine.chatRequestTimeout,
            6
        )
    }
}

// MARK: - Google endpoint fallback

/// Records every Google request and answers each call from a scripted
/// `(body, status)` list.
private final class GoogleFetchScript: Sendable {
    private struct State {
        var index = 0
        var requests: [URLRequest] = []
    }

    private let lock = OSAllocatedUnfairLock<State>(
        initialState: State()
    )
    private let responses: [(Data, Int)]

    init(_ responses: [(Data, Int)]) {
        self.responses = responses
    }

    func next(_ request: URLRequest) -> (Data, Int) {
        lock.withLock {
            $0.requests.append(request)
            defer { $0.index += 1 }
            guard $0.index < responses.count else {
                return (Data(), 500)
            }
            return responses[$0.index]
        }
    }

    var requests: [URLRequest] {
        lock.withLock { $0.requests }
    }

    var callCount: Int {
        lock.withLock { $0.index }
    }
}

private let primaryGooglePayload = Data(
    #"[[["hello world","你好",null,null,10]],null,"ko"]"#.utf8
)

final class OnlineTranslationGoogleEndpointTests: XCTestCase {
    private func makeRequest() -> TranslationRequest {
        TranslationRequest(
            candidate: Candidate(text: "你好", kind: .word),
            direction: TranslationDirection(target: .korean)
        )
    }

    private func makeEngine(
        _ fetch: @escaping OnlineTranslationEngine.GoogleEndpointFetch
    ) throws -> OnlineTranslationEngine {
        try OnlineTranslationEngine(
            provider: .google,
            googleEndpointFetch: fetch
        )
    }

    func testPrimarySuccessSkipsFallbackEndpoint() async throws {
        let script = GoogleFetchScript([(primaryGooglePayload, 200)])
        let engine = try makeEngine { request in
            script.next(request)
        }

        let result = try await engine.translate(makeRequest())

        XCTAssertEqual(result?.text, "hello world")
        XCTAssertEqual(script.callCount, 1)
        XCTAssertEqual(
            script.requests.first?.url?.host,
            "translate.googleapis.com"
        )
    }

    func testRateLimitedPrimarySwitchesToFallbackEndpoint()
        async throws
    {
        let script = GoogleFetchScript([
            (Data(), 429),
            (Data(#"["안녕하세요"]"#.utf8), 200),
        ])
        let engine = try makeEngine { request in
            script.next(request)
        }

        let result = try await engine.translate(makeRequest())

        XCTAssertEqual(result?.text, "안녕하세요")
        XCTAssertEqual(script.callCount, 2)
        let fallbackRequest = try XCTUnwrap(script.requests.dropFirst().first)
        let fallbackURL = try XCTUnwrap(fallbackRequest.url)
        XCTAssertEqual(fallbackURL.host, "clients5.google.com")
        XCTAssertEqual(fallbackURL.path, "/translate_a/t")
        let components = URLComponents(
            url: fallbackURL,
            resolvingAgainstBaseURL: false
        )
        let query = Dictionary(
            uniqueKeysWithValues: (components?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(query["client"], "dict-chrome-ex")
        XCTAssertEqual(query["sl"], "zh-CN")
        XCTAssertEqual(query["tl"], "ko")
        XCTAssertEqual(query["q"], "你好")
    }

    func testFallbackParsesNestedArrayShape() async throws {
        let script = GoogleFetchScript([
            (Data(), 429),
            (Data(#"[["안녕하세요","zh-CN"]]"#.utf8), 200),
        ])
        let engine = try makeEngine { request in
            script.next(request)
        }

        let result = try await engine.translate(makeRequest())

        XCTAssertEqual(result?.text, "안녕하세요")
        XCTAssertEqual(script.callCount, 2)
    }

    func testServerErrorPrimaryAlsoSwitchesToFallback() async throws {
        let script = GoogleFetchScript([
            (Data(), 503),
            (Data(#"["ok"]"#.utf8), 200),
        ])
        let engine = try makeEngine { request in
            script.next(request)
        }

        let result = try await engine.translate(makeRequest())

        XCTAssertEqual(result?.text, "ok")
        XCTAssertEqual(script.callCount, 2)
    }

    func testBothEndpointsRateLimitedThrowsRateLimitError()
        async throws
    {
        let script = GoogleFetchScript([(Data(), 429), (Data(), 429)])
        let engine = try makeEngine { request in
            script.next(request)
        }

        do {
            _ = try await engine.translate(makeRequest())
            XCTFail("Both rate-limited endpoints must throw")
        } catch let error as OnlineTranslationError {
            guard case .rateLimited(429) = error else {
                return XCTFail("Expected rateLimited(429), got \(error)")
            }
            XCTAssertTrue(
                error.localizedDescription.contains("429"),
                "Rate-limit error must mention the status: \(error.localizedDescription)"
            )
        }
        XCTAssertEqual(script.callCount, 2)
    }

    func testPrimaryNonRetryableErrorSkipsFallback() async throws {
        let script = GoogleFetchScript([(Data(), 403)])
        let engine = try makeEngine { request in
            script.next(request)
        }

        do {
            _ = try await engine.translate(makeRequest())
            XCTFail("A 403 primary response must throw")
        } catch let error as OnlineTranslationError {
            guard case .server(403) = error else {
                return XCTFail("Expected server(403), got \(error)")
            }
        }
        XCTAssertEqual(script.callCount, 1)
    }

    func testGoogleRequestsCarryBrowserHeaders() {
        let primary = OnlineTranslationEngine.googlePrimaryRequest(
            target: .korean,
            text: "你好"
        )
        let fallback = OnlineTranslationEngine.googleFallbackRequest(
            target: .korean,
            text: "你好"
        )
        for request in [primary, fallback] {
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "User-Agent"),
                OnlineTranslationEngine.googleUserAgent
            )
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Accept"),
                OnlineTranslationEngine.googleAcceptHeader
            )
        }
        XCTAssertEqual(primary.url?.host, "translate.googleapis.com")
        XCTAssertEqual(fallback.url?.host, "clients5.google.com")
        XCTAssertEqual(fallback.url?.path, "/translate_a/t")
    }

    func testFallbackTriggerCoversRateLimitAndServerErrors() {
        XCTAssertTrue(
            OnlineTranslationEngine.shouldRetryGoogleViaFallback(
                statusCode: 429
            )
        )
        XCTAssertTrue(
            OnlineTranslationEngine.shouldRetryGoogleViaFallback(
                statusCode: 500
            )
        )
        XCTAssertTrue(
            OnlineTranslationEngine.shouldRetryGoogleViaFallback(
                statusCode: 503
            )
        )
        XCTAssertFalse(
            OnlineTranslationEngine.shouldRetryGoogleViaFallback(
                statusCode: 200
            )
        )
        XCTAssertFalse(
            OnlineTranslationEngine.shouldRetryGoogleViaFallback(
                statusCode: 403
            )
        )
        XCTAssertFalse(
            OnlineTranslationEngine.shouldRetryGoogleViaFallback(
                statusCode: 404
            )
        )
    }

    func testDecodeGooglePrimaryTranslationJoinsSegmentHeads()
        throws
    {
        XCTAssertEqual(
            try OnlineTranslationEngine.decodeGooglePrimaryTranslation(
                from: primaryGooglePayload
            ),
            "hello world"
        )
    }

    func testDecodeGoogleFallbackTranslationAcceptsBothShapes()
        throws
    {
        XCTAssertEqual(
            try OnlineTranslationEngine.decodeGoogleFallbackTranslation(
                from: Data(#"["안녕하세요"]"#.utf8)
            ),
            "안녕하세요"
        )
        XCTAssertEqual(
            try OnlineTranslationEngine.decodeGoogleFallbackTranslation(
                from: Data(#"[["안녕하세요","zh-CN"]]"#.utf8)
            ),
            "안녕하세요"
        )
        XCTAssertNil(
            try OnlineTranslationEngine.decodeGoogleFallbackTranslation(
                from: Data("[]".utf8)
            )
        )
        XCTAssertNil(
            try OnlineTranslationEngine.decodeGoogleFallbackTranslation(
                from: Data(#"[""]"#.utf8)
            )
        )
        XCTAssertThrowsError(
            try OnlineTranslationEngine
                .decodeGoogleFallbackTranslation(
                    from: Data("not json".utf8)
                )
        )
    }
}