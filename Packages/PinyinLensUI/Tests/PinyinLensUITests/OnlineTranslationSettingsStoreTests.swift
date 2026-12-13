import Foundation
import PinyinLensCore
import XCTest

@testable import PinyinLensUI

@MainActor
final class OnlineTranslationSettingsStoreTests: XCTestCase {
    func testLoadsSavedEndpointAndModelFromDefaults() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(
            "https://saved.example.com/v1/chat/completions",
            forKey: OnlineTranslationSettingsStore.endpointDefaultsKey
        )
        defaults.set(
            "saved-model",
            forKey: OnlineTranslationSettingsStore.modelDefaultsKey
        )

        let store = OnlineTranslationSettingsStore(defaults: defaults)

        XCTAssertEqual(
            store.savedEndpoint,
            "https://saved.example.com/v1/chat/completions"
        )
        XCTAssertEqual(store.savedModel, "saved-model")
        XCTAssertEqual(
            store.endpointInput,
            "https://saved.example.com/v1/chat/completions"
        )
        XCTAssertEqual(store.modelInput, "saved-model")
        XCTAssertEqual(store.apiKeyInput, "")
        XCTAssertTrue(store.hasSavedSettings)
        XCTAssertNil(store.statusMessage)
    }

    func testSavePersistsNormalizedSettingsAndRunsReload() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = FakeSecretStore(
            account: "https://api.example.com/v1/chat/completions"
        )
        var reloadCount = 0
        let store = OnlineTranslationSettingsStore(
            defaults: defaults,
            secretStoreFactory: { _, _ in keychain },
            onSaved: { reloadCount += 1 }
        )

        store.endpointInput = "https://api.example.com/v1"
        store.modelInput = "gpt-test"
        store.apiKeyInput = "sk-test"
        await store.saveAndEnable()

        XCTAssertEqual(store.statusMessage, "已保存")
        XCTAssertFalse(store.statusIsError)
        XCTAssertEqual(
            keychain.savedKeys[
                "https://api.example.com/v1/chat/completions"
            ],
            "sk-test"
        )
        XCTAssertEqual(
            defaults.string(
                forKey: OnlineTranslationSettingsStore.endpointDefaultsKey
            ),
            "https://api.example.com/v1/chat/completions"
        )
        XCTAssertEqual(
            defaults.string(
                forKey: OnlineTranslationSettingsStore.modelDefaultsKey
            ),
            "gpt-test"
        )
        XCTAssertEqual(reloadCount, 1)
        XCTAssertEqual(store.apiKeyInput, "")
        XCTAssertEqual(
            store.endpointInput,
            "https://api.example.com/v1/chat/completions"
        )
    }

    func testResaveWithEmptyKeyFieldKeepsExistingKey() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = FakeSecretStore(
            account: "https://api.example.com/v1/chat/completions"
        )
        keychain.savedKeys[keychain.account] = "sk-existing"
        let store = OnlineTranslationSettingsStore(
            defaults: defaults,
            secretStoreFactory: { _, _ in keychain }
        )

        store.endpointInput = "https://api.example.com/v1"
        store.modelInput = "gpt-test"
        await store.saveAndEnable()

        XCTAssertFalse(store.statusIsError)
        XCTAssertEqual(
            keychain.savedKeys[keychain.account],
            "sk-existing"
        )
        XCTAssertEqual(keychain.readCount, 1)
        XCTAssertEqual(keychain.saveCount, 0)
    }

    func testSaveWithoutExistingKeyReportsMissingKey() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = FakeSecretStore(
            account: "https://api.example.com/v1/chat/completions"
        )
        let store = OnlineTranslationSettingsStore(
            defaults: defaults,
            secretStoreFactory: { _, _ in keychain }
        )

        store.endpointInput = "https://api.example.com/v1"
        store.modelInput = "gpt-test"
        await store.saveAndEnable()

        XCTAssertTrue(store.statusIsError)
        XCTAssertEqual(
            store.statusMessage,
            OnlineTranslationError.missingKey.localizedDescription
        )
        XCTAssertEqual(
            defaults.string(
                forKey: OnlineTranslationSettingsStore.endpointDefaultsKey
            ),
            nil
        )
    }

    func testInvalidEndpointFailsValidation() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = OnlineTranslationSettingsStore(defaults: defaults)

        store.endpointInput = "not-a-url"
        store.modelInput = "gpt-test"
        await store.saveAndEnable()

        XCTAssertTrue(store.statusIsError)
        XCTAssertEqual(
            store.statusMessage,
            OnlineTranslationError.invalidSettings.localizedDescription
        )
    }

    func testRefreshSavedSettingsDiscardsDraftEdits() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(
            "https://saved.example.com/v1",
            forKey: OnlineTranslationSettingsStore.endpointDefaultsKey
        )
        defaults.set(
            "saved-model",
            forKey: OnlineTranslationSettingsStore.modelDefaultsKey
        )
        let store = OnlineTranslationSettingsStore(defaults: defaults)

        store.endpointInput = "draft"
        store.modelInput = "draft"
        store.apiKeyInput = "draft-key"
        store.refreshSavedSettings()

        XCTAssertEqual(
            store.endpointInput,
            "https://saved.example.com/v1"
        )
        XCTAssertEqual(store.modelInput, "saved-model")
        XCTAssertEqual(store.apiKeyInput, "")
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite =
            "OnlineTranslationSettingsStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }
}

@MainActor
private final class FakeSecretStore: OnlineTranslationSecretStore {
    let account: String
    var savedKeys: [String: String] = [:]
    private(set) var readCount = 0
    private(set) var saveCount = 0

    init(account: String) {
        self.account = account
    }

    func saveKey(_ key: String) throws {
        saveCount += 1
        savedKeys[account] = key
    }

    func readKey() throws -> String {
        readCount += 1
        guard let key = savedKeys[account] else {
            throw OnlineTranslationError.missingKey
        }
        return key
    }
}