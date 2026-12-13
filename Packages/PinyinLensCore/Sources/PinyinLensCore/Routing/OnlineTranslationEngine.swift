import Foundation
import LocalAuthentication
import Security
import os

public enum OnlineTranslationProvider: String, CaseIterable, Sendable {
    case google = "online-google"
    case index = "online-index"
    case custom = "online-custom"

    public var title: String {
        switch self {
        case .google: "Google 翻译"
        case .index: "哔哩哔哩 Index 翻译"
        case .custom: "自定义翻译 API"
        }
    }
}

/// Thread-safe in-memory cache of API keys already read from the Keychain.
///
/// Every translation previously paid a fixed Keychain round trip. Caching the
/// read key per endpoint removes that cost while keeping Keychain as the only
/// durable store.
final class CustomTranslationKeyCache: Sendable {
    private let keys = OSAllocatedUnfairLock(
        initialState: [String: String]()
    )

    func key(for endpoint: String) -> String? {
        keys.withLock { $0[endpoint] }
    }

    func store(_ key: String, for endpoint: String) {
        keys.withLock { $0[endpoint] = key }
    }

    func remove(for endpoint: String) {
        _ = keys.withLock { $0.removeValue(forKey: endpoint) }
    }

    var count: Int {
        keys.withLock { $0.count }
    }
}

/// Keychain access seam. Production uses `SystemCustomTranslationKeychain`;
/// tests inject a fake so cache refresh is verifiable without a live
/// Keychain.
protocol CustomTranslationKeyWriting: Sendable {
    func write(_ key: String, for endpoint: String) throws
    func read(for endpoint: String) throws -> String
}

struct SystemCustomTranslationKeychain: CustomTranslationKeyWriting {
    private let service: String

    init(service: String) {
        self.service = service
    }

    func write(_ key: String, for endpoint: String) throws {
        let data = Data(key.utf8)
        var status = SecItemUpdate(query(for: endpoint) as CFDictionary, [
            kSecValueData as String: data,
        ] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(for: endpoint)
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw OnlineTranslationError.keychain
        }
    }

    func read(for endpoint: String) throws -> String {
        var request = query(for: endpoint)
        request[kSecReturnData as String] = true
        let authentication = LAContext()
        authentication.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = authentication
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound {
            throw OnlineTranslationError.missingKey
        }
        guard status == errSecSuccess, let data = result as? Data,
            let key = String(data: data, encoding: .utf8)
        else { throw OnlineTranslationError.keychain }
        return key
    }

    private func query(for endpoint: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: endpoint,
        ]
    }
}

public struct CustomTranslationSettings: Sendable {
    public static let endpointKey = "translation.custom.endpoint"
    public static let modelKey = "translation.custom.model"
    private static let service = "com.local.pinyinlens.translation-api"
    private static let sharedKeyCache = CustomTranslationKeyCache()

    /// Test seam: the process-wide key cache used by `readKey`/`saveKey`.
    static var sharedKeyCacheForTesting: CustomTranslationKeyCache {
        sharedKeyCache
    }

    public let endpoint: URL
    public let model: String
    private let keyStore: any CustomTranslationKeyWriting
    private let keyCache: CustomTranslationKeyCache

    public init(endpoint: String, model: String) throws {
        guard let components = URLComponents(
            string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        ), components.scheme?.lowercased() == "https",
            let host = components.host, !host.isEmpty,
            components.user == nil, components.password == nil,
            components.query == nil, components.fragment == nil,
            let url = components.url,
            !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw OnlineTranslationError.invalidSettings }

        if url.path.hasSuffix("/chat/completions") {
            self.endpoint = url
        } else {
            self.endpoint = url.appending(path: "chat/completions")
        }
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.keyStore = SystemCustomTranslationKeychain(
            service: Self.service
        )
        self.keyCache = Self.sharedKeyCache
    }

    init(
        endpoint: URL,
        model: String,
        keyStore: any CustomTranslationKeyWriting,
        keyCache: CustomTranslationKeyCache
    ) {
        self.endpoint = endpoint
        self.model = model
        self.keyStore = keyStore
        self.keyCache = keyCache
    }

    public func saveKey(_ key: String) throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isNewline)
        else { throw OnlineTranslationError.missingKey }
        try keyStore.write(value, for: endpoint.absoluteString)
        keyCache.store(value, for: endpoint.absoluteString)
    }

    public func readKey() throws -> String {
        let cacheKey = endpoint.absoluteString
        if let cached = keyCache.key(for: cacheKey) {
            return cached
        }
        let key = try keyStore.read(for: cacheKey)
        keyCache.store(key, for: cacheKey)
        return key
    }
}

public enum OnlineTranslationError: Error, LocalizedError {
    case invalidSettings, missingKey, keychain, invalidResponse
    case server(Int)
    case rateLimited(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidSettings: "请填写 HTTPS API 地址和模型名。"
        case .missingKey: "请先保存此地址的 API Key。"
        case .keychain: "无法访问本机钥匙串。"
        case .invalidResponse: "翻译服务返回了无法识别的内容。"
        case .server(let status): "翻译服务请求失败（HTTP \(status)）。"
        case .rateLimited(let status):
            "翻译服务触发限流（HTTP \(status)），请稍后再试。"
        }
    }
}

public struct OnlineTranslationEngine: TranslationEngine {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    /// Compact timeouts keep failed online routes from blocking the next word.
    static let googleRequestTimeout: TimeInterval = 5
    static let chatRequestTimeout: TimeInterval = 6
    static let chatMaxTokens = 64

    /// Connection-reusing, low-latency session shared by all providers.
    static func makeSharedSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest =
            chatRequestTimeout + googleRequestTimeout
        return configuration
    }

    private static let session = URLSession(
        configuration: makeSharedSessionConfiguration()
    )

    /// Test seam: performs one Google HTTP GET and returns its body
    /// together with the HTTP status code. Production uses the shared
    /// session; unit tests inject a fake so endpoint switching and
    /// response parsing are verifiable without network access.
    typealias GoogleEndpointFetch =
        @Sendable (_ request: URLRequest) async throws -> (Data, Int)

    private static let defaultGoogleEndpointFetch: GoogleEndpointFetch = {
        request in
        let (data, response) = try await session.data(
            for: request,
            delegate: NoRedirects()
        )
        guard let response = response as? HTTPURLResponse else {
            throw OnlineTranslationError.invalidResponse
        }
        return (data, response.statusCode)
    }

    private let provider: OnlineTranslationProvider
    private let custom: CustomTranslationSettings?
    private let googleEndpointFetch: GoogleEndpointFetch

    public init(provider: OnlineTranslationProvider) throws {
        try self.init(
            provider: provider,
            googleEndpointFetch: Self.defaultGoogleEndpointFetch
        )
    }

    init(
        provider: OnlineTranslationProvider,
        googleEndpointFetch: @escaping GoogleEndpointFetch
    ) throws {
        self.provider = provider
        self.googleEndpointFetch = googleEndpointFetch
        if provider == .custom {
            let defaults = UserDefaults.standard
            let settings = try CustomTranslationSettings(
                endpoint: defaults.string(forKey: CustomTranslationSettings.endpointKey) ?? "",
                model: defaults.string(forKey: CustomTranslationSettings.modelKey) ?? ""
            )
            _ = try settings.readKey()
            self.custom = settings
        } else {
            self.custom = nil
        }
    }

    public func supports(_ direction: TranslationDirection) async -> Bool {
        direction.source == .simplifiedChinese
    }

    public func translate(_ input: TranslationRequest) async throws -> TranslationResult? {
        let target = input.direction.target
        let text = input.candidate.text
        let translation: String?
        if provider == .google {
            translation = try await translateViaGoogle(
                target: target,
                text: text
            )
        } else {
            let endpoint = custom?.endpoint ?? URL(
                string: "https://index-translate.bilibili.com/v1/chat/completions"
            )!
            var chat = URLRequest(
                url: endpoint,
                timeoutInterval: Self.chatRequestTimeout
            )
            chat.httpMethod = "POST"
            chat.setValue("application/json", forHTTPHeaderField: "Content-Type")
            chat.setValue(
                "text/event-stream",
                forHTTPHeaderField: "Accept"
            )
            let payload = Self.chatCompletionPayload(
                target: target,
                text: text,
                model: custom?.model ?? "Index-Translate-35B-A3B",
                isIndex: provider == .index
            )
            if let custom {
                chat.setValue("Bearer \(try custom.readKey())", forHTTPHeaderField: "Authorization")
            } else {
                chat.setValue("Index-Translate-Client/1.0", forHTTPHeaderField: "User-Agent")
            }
            chat.httpBody = try JSONSerialization.data(withJSONObject: payload)

            // Streaming first-token latency matters while typing. Providers or
            // proxies that ignore `stream: true` answer with plain JSON; fall
            // back to the JSON parser for full compatibility.
            let (bytes, response) = try await Self.session.bytes(
                for: chat,
                delegate: NoRedirects()
            )
            guard let response = response as? HTTPURLResponse else {
                throw OnlineTranslationError.invalidResponse
            }
            guard (200..<300).contains(response.statusCode) else {
                throw OnlineTranslationError.server(response.statusCode)
            }
            let contentType =
                response.value(forHTTPHeaderField: "Content-Type")?
                .lowercased() ?? ""
            if contentType.contains("text/event-stream") {
                translation = try await Self.collectStreamingTranslation(
                    lines: bytes.lines
                )
            } else {
                var data = Data()
                for try await byte in bytes {
                    data.append(byte)
                }
                translation = try Self.decodeChatTranslation(from: data)
            }
        }
        guard let translation, !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw OnlineTranslationError.invalidResponse }
        let singleLine = translation.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        return TranslationResult(text: singleLine)
    }

    // MARK: - Google endpoints

    /// Standard browser request headers. The anonymous `gtx` endpoint
    /// treats bare script requests as bots and answers with HTTP 429
    /// quickly; presenting like a browser reduces false rate limiting.
    static let googleUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
    static let googleAcceptHeader =
        "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"

    private static func applyGoogleBrowserHeaders(
        to request: inout URLRequest
    ) {
        request.setValue(
            googleUserAgent,
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue(
            googleAcceptHeader,
            forHTTPHeaderField: "Accept"
        )
    }

    static func googlePrimaryRequest(
        target: TranslationTarget,
        text: String
    ) -> URLRequest {
        var components = URLComponents(
            string: "https://translate.googleapis.com/translate_a/single"
        )!
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "zh-CN"),
            URLQueryItem(name: "tl", value: target.rawValue),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text),
        ]
        var request = URLRequest(
            url: components.url!,
            timeoutInterval: Self.googleRequestTimeout
        )
        applyGoogleBrowserHeaders(to: &request)
        return request
    }

    /// Alternate Google endpoint tried when the primary endpoint is
    /// rate-limited (HTTP 429) or unhealthy (5xx). It answers with a
    /// JSON string array such as `["译文"]` or a nested array such as
    /// `[["译文", "zh-CN"]]`.
    static func googleFallbackRequest(
        target: TranslationTarget,
        text: String
    ) -> URLRequest {
        var components = URLComponents(
            string: "https://clients5.google.com/translate_a/t"
        )!
        components.queryItems = [
            URLQueryItem(name: "client", value: "dict-chrome-ex"),
            URLQueryItem(name: "sl", value: "zh-CN"),
            URLQueryItem(name: "tl", value: target.rawValue),
            URLQueryItem(name: "q", value: text),
        ]
        var request = URLRequest(
            url: components.url!,
            timeoutInterval: Self.googleRequestTimeout
        )
        applyGoogleBrowserHeaders(to: &request)
        return request
    }

    /// Whether a Google endpoint status should trigger an automatic
    /// retry against the alternate endpoint: rate limiting (429) or a
    /// server-side failure (5xx).
    static func shouldRetryGoogleViaFallback(
        statusCode: Int
    ) -> Bool {
        statusCode == 429 || (500..<600).contains(statusCode)
    }

    static func googleTranslationError(
        statusCode: Int
    ) -> OnlineTranslationError {
        statusCode == 429
            ? .rateLimited(statusCode)
            : .server(statusCode)
    }

    /// Translates through Google with automatic endpoint fallback: the
    /// primary `translate.googleapis.com` endpoint first, then the
    /// alternate `clients5.google.com` endpoint. When the alternate
    /// endpoint is rate-limited too, a clear rate-limit error is thrown
    /// so callers can fall back to another translation source.
    private func translateViaGoogle(
        target: TranslationTarget,
        text: String
    ) async throws -> String? {
        let (primaryData, primaryStatus) = try await googleEndpointFetch(
            Self.googlePrimaryRequest(target: target, text: text)
        )
        if Self.shouldRetryGoogleViaFallback(
            statusCode: primaryStatus
        ) {
            // Primary endpoint is rate-limited or unhealthy: try the
            // alternate Google endpoint before giving up.
            let (fallbackData, fallbackStatus) =
                try await googleEndpointFetch(
                    Self.googleFallbackRequest(
                        target: target,
                        text: text
                    )
                )
            guard (200..<300).contains(fallbackStatus) else {
                throw Self.googleTranslationError(
                    statusCode: fallbackStatus
                )
            }
            return try Self.decodeGoogleFallbackTranslation(
                from: fallbackData
            )
        }
        guard (200..<300).contains(primaryStatus) else {
            throw Self.googleTranslationError(
                statusCode: primaryStatus
            )
        }
        return try Self.decodeGooglePrimaryTranslation(
            from: primaryData
        )
    }

    /// Parses the primary endpoint's nested segment array
    /// (`[[["译文", "source", ...]], ...]`).
    static func decodeGooglePrimaryTranslation(
        from data: Data
    ) throws -> String? {
        let rows = try JSONSerialization.jsonObject(with: data) as? [Any]
        let segments = rows?.first as? [[Any]]
        return segments?.compactMap { $0.first as? String }.joined()
    }

    /// Parses the alternate endpoint's answer, which arrives either as a
    /// flat string array `["译文"]` or as a nested array
    /// `[["译文", "zh-CN"]]`. Both shapes are supported; rows without
    /// text are ignored.
    static func decodeGoogleFallbackTranslation(
        from data: Data
    ) throws -> String? {
        guard
            let rows = try JSONSerialization.jsonObject(with: data)
                as? [Any]
        else {
            return nil
        }
        var parts: [String] = []
        for row in rows {
            if let text = row as? String {
                parts.append(text)
            } else if let nested = row as? [Any],
                let text = nested.first as? String
            {
                parts.append(text)
            }
        }
        let joined = parts.joined()
        return joined.isEmpty ? nil : joined
    }

    /// Short, fast-prefill chat payload. Short-word translations fit in 64
    /// tokens, and `stream: true` unlocks incremental delta reading.
    static func chatCompletionPayload(
        target: TranslationTarget,
        text: String,
        model: String,
        isIndex: Bool
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "model": model,
            "messages": [
                [
                    "role": "system",
                    "content":
                        "Translate Simplified Chinese to \(target.chineseDisplayName). Output only the translation.",
                ],
                [
                    "role": "user",
                    "content": text,
                ],
            ],
            "max_tokens": chatMaxTokens,
            "stream": true,
        ]
        if isIndex {
            payload["chat_template_kwargs"] = ["enable_thinking": false]
        }
        return payload
    }

    /// Parses one `data: {...}` SSE payload and returns its delta content.
    static func decodeStreamingDelta(from payload: String) -> String? {
        guard let data = payload.data(using: .utf8),
            let chunk = try? JSONDecoder().decode(
                ChatCompletionChunk.self,
                from: data
            )
        else { return nil }
        return chunk.choices.first?.delta?.content
    }

    /// Consumes SSE lines, accumulating delta content. Stops at `[DONE]` or
    /// as soon as a complete non-empty translation line has been seen, which
    /// keeps first-token and total latency low for short-word translation.
    static func collectStreamingTranslation(
        lines: some AsyncSequence<String, any Error>
    ) async throws -> String? {
        var accumulated = ""
        for try await line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = trimmed
                .dropFirst(5)
                .trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let content = decodeStreamingDelta(from: payload),
                !content.isEmpty
            else { continue }
            accumulated += content
            if !accumulated
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty,
                accumulated.contains(where: \.isNewline)
            {
                break
            }
        }
        let trimmed = accumulated.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        return trimmed.isEmpty ? nil : accumulated
    }

    /// Compatibility path for endpoints that answer plain JSON instead of SSE.
    static func decodeChatTranslation(from data: Data) throws -> String? {
        try JSONDecoder().decode(ChatResponse.self, from: data)
            .choices.first?.message.content
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
        }
        let choices: [Choice]
    }

    private struct ChatCompletionChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { let content: String? }
            let delta: Delta?
        }
        let choices: [Choice]
    }
}