import Foundation
import PinyinLensCore
import Observation

/// Keychain operations for one saved custom API endpoint.
///
/// The default implementation reuses `CustomTranslationSettings`, so the
/// storage keys and Keychain service stay identical and keys saved by
/// earlier versions remain usable.
@MainActor
public protocol OnlineTranslationSecretStore {
    func saveKey(_ key: String) throws
    func readKey() throws -> String
}

@MainActor
struct CustomTranslationSecretStore: OnlineTranslationSecretStore {
    private let settings: CustomTranslationSettings

    init(endpoint: String, model: String) throws {
        settings = try CustomTranslationSettings(
            endpoint: endpoint,
            model: model
        )
    }

    func saveKey(_ key: String) throws {
        try settings.saveKey(key)
    }

    func readKey() throws -> String {
        try settings.readKey()
    }
}

/// Owns the custom online translation API form: draft fields, validated
/// saving through `CustomTranslationSettings` (UserDefaults keys plus
/// Keychain), and the reload callback into the translation coordinator.
@MainActor
@Observable
public final class OnlineTranslationSettingsStore {
    public static let endpointDefaultsKey =
        CustomTranslationSettings.endpointKey
    public static let modelDefaultsKey = CustomTranslationSettings.modelKey

    // MARK: - Draft form state

    public var endpointInput: String
    public var modelInput: String
    public var apiKeyInput: String

    // MARK: - Persisted state

    public private(set) var savedEndpoint: String
    public private(set) var savedModel: String
    public private(set) var statusMessage: String?
    public private(set) var statusIsError = false

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private let makeSecretStore:
        @MainActor (String, String) throws
        -> OnlineTranslationSecretStore
    @ObservationIgnored
    private let onSaved: @MainActor () async -> Void

    public var hasSavedSettings: Bool {
        !savedEndpoint.isEmpty && !savedModel.isEmpty
    }

    public init(
        defaults: UserDefaults = .standard,
        secretStoreFactory:
            (@MainActor (String, String) throws
                -> OnlineTranslationSecretStore)? = nil,
        onSaved: @escaping @MainActor () async -> Void = {}
    ) {
        self.defaults = defaults
        self.makeSecretStore = secretStoreFactory ?? {
            endpoint, model in
            try CustomTranslationSecretStore(
                endpoint: endpoint,
                model: model
            )
        }
        self.onSaved = onSaved
        let endpoint =
            defaults.string(forKey: Self.endpointDefaultsKey) ?? ""
        let model = defaults.string(forKey: Self.modelDefaultsKey) ?? ""
        savedEndpoint = endpoint
        savedModel = model
        endpointInput = endpoint
        modelInput = model
        apiKeyInput = ""
    }

    /// Validates and persists the draft. Leaving the API Key field empty
    /// keeps the key already stored for this endpoint; a non-empty field
    /// replaces it. On success the saved values are reloaded into the form
    /// and `onSaved` runs so the translation configuration is re-armed.
    public func saveAndEnable() async {
        do {
            let settings = try CustomTranslationSettings(
                endpoint: endpointInput,
                model: modelInput
            )
            let secretStore = try makeSecretStore(
                settings.endpoint.absoluteString,
                settings.model
            )
            if apiKeyInput
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
            {
                // Validate that a key already exists for this endpoint.
                _ = try secretStore.readKey()
            } else {
                try secretStore.saveKey(apiKeyInput)
            }
            defaults.set(
                settings.endpoint.absoluteString,
                forKey: Self.endpointDefaultsKey
            )
            defaults.set(
                settings.model,
                forKey: Self.modelDefaultsKey
            )
            savedEndpoint = settings.endpoint.absoluteString
            savedModel = settings.model
            endpointInput = savedEndpoint
            modelInput = savedModel
            apiKeyInput = ""
            statusMessage = "已保存"
            statusIsError = false
            await onSaved()
        } catch {
            statusMessage = error.localizedDescription
            statusIsError = true
        }
    }

    /// Reloads persisted values, discarding unsaved draft edits.
    public func refreshSavedSettings() {
        let endpoint =
            defaults.string(forKey: Self.endpointDefaultsKey) ?? ""
        let model = defaults.string(forKey: Self.modelDefaultsKey) ?? ""
        savedEndpoint = endpoint
        savedModel = model
        endpointInput = endpoint
        modelInput = model
        apiKeyInput = ""
        statusMessage = nil
        statusIsError = false
    }
}