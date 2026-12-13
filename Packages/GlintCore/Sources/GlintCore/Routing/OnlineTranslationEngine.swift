import Foundation
import LocalAuthentication
import Security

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

public struct CustomTranslationSettings: Sendable {
    public static let endpointKey = "translation.custom.endpoint"
    public static let modelKey = "translation.custom.model"
    private static let service = "com.local.glint.translation-api"

    public let endpoint: URL
    public let model: String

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
    }

    public func saveKey(_ key: String) throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isNewline)
        else { throw OnlineTranslationError.missingKey }
        let data = Data(value.utf8)
        var status = SecItemUpdate(query as CFDictionary, [
            kSecValueData as String: data,
        ] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw OnlineTranslationError.keychain
        }
    }

    public func readKey() throws -> String {
        var request = query
        request[kSecReturnData as String] = true
        let authentication = LAContext()
        authentication.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = authentication
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { throw OnlineTranslationError.missingKey }
        guard status == errSecSuccess, let data = result as? Data,
            let key = String(data: data, encoding: .utf8)
        else { throw OnlineTranslationError.keychain }
        return key
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: endpoint.absoluteString,
        ]
    }
}

public enum OnlineTranslationError: Error, LocalizedError {
    case invalidSettings, missingKey, keychain, invalidResponse
    case server(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidSettings: "请填写 HTTPS API 地址和模型名。"
        case .missingKey: "请先保存此地址的 API Key。"
        case .keychain: "无法访问本机钥匙串。"
        case .invalidResponse: "翻译服务返回了无法识别的内容。"
        case .server(let status): "翻译服务请求失败（HTTP \(status)）。"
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

    private static let session = URLSession(configuration: .ephemeral)
    private let provider: OnlineTranslationProvider
    private let custom: CustomTranslationSettings?

    public init(provider: OnlineTranslationProvider) throws {
        self.provider = provider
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
        let request: URLRequest
        if provider == .google {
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
            request = URLRequest(url: components.url!, timeoutInterval: 8)
        } else {
            let endpoint = custom?.endpoint ?? URL(
                string: "https://index-translate.bilibili.com/v1/chat/completions"
            )!
            var chat = URLRequest(url: endpoint, timeoutInterval: 10)
            chat.httpMethod = "POST"
            chat.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var payload: [String: Any] = [
                "model": custom?.model ?? "Index-Translate-35B-A3B",
                "messages": [[
                    "role": "user",
                    "content": "请将以下中文文本翻译为\(target.chineseDisplayName)，直接输出翻译结果，不要进行任何解释。\n\n\(text)",
                ]],
                "max_tokens": 256,
                "stream": false,
            ]
            if let custom {
                chat.setValue("Bearer \(try custom.readKey())", forHTTPHeaderField: "Authorization")
            } else {
                chat.setValue("Index-Translate-Client/1.0", forHTTPHeaderField: "User-Agent")
                payload["chat_template_kwargs"] = ["enable_thinking": false]
            }
            chat.httpBody = try JSONSerialization.data(withJSONObject: payload)
            request = chat
        }

        let (data, response) = try await Self.session.data(for: request, delegate: NoRedirects())
        guard let response = response as? HTTPURLResponse else {
            throw OnlineTranslationError.invalidResponse
        }
        guard (200..<300).contains(response.statusCode) else {
            throw OnlineTranslationError.server(response.statusCode)
        }
        let translation: String?
        if provider == .google {
            let rows = try JSONSerialization.jsonObject(with: data) as? [Any]
            let segments = rows?.first as? [[Any]]
            translation = segments?.compactMap { $0.first as? String }.joined()
        } else {
            translation = try JSONDecoder().decode(ChatResponse.self, from: data)
                .choices.first?.message.content
        }
        guard let translation, !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw OnlineTranslationError.invalidResponse }
        let singleLine = translation.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        return TranslationResult(text: singleLine)
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
        }
        let choices: [Choice]
    }
}
