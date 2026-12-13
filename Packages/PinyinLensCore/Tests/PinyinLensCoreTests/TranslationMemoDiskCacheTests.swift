import Foundation
import XCTest

@testable import PinyinLensCore

final class TranslationMemoDiskCacheTests: XCTestCase {
    private actor OperationCounter {
        private(set) var value = 0

        func increment() -> Int {
            value += 1
            return value
        }
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(
            path: "pinyinlens-memo-disk-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true
        )
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    private func makeCacheFileURL(
        in directory: URL
    ) -> URL {
        directory.appending(path: "translation-cache-v1.json")
    }

    private func waitForFile(
        _ url: URL,
        timeout: TimeInterval = 3
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: url.path) {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for \(url.lastPathComponent)")
    }

    private func waitForMemoHit(
        _ memo: TranslationMemo,
        key: TranslationMemoKey,
        timeout: TimeInterval = 3
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await memo.peek(for: key) != nil {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for disk cache load")
    }

    private func makeKey(
        text: String,
        configuration: String = "target=en|model=test"
    ) -> TranslationMemoKey {
        TranslationMemoKey(
            text: text,
            direction: .simplifiedChineseToEnglish,
            mode: .dictionaryFirst,
            configuration: configuration,
            includesAlternatives: false
        )
    }

    func testPlainTextEntrySurvivesReinitialization() async throws {
        let directory = try makeTemporaryDirectory()
        let fileURL = makeCacheFileURL(in: directory)
        let memo = TranslationMemo(
            diskCacheURL: fileURL,
            diskSaveDebounce: .milliseconds(40)
        )
        let key = makeKey(text: "你好")

        let first = try await memo.resolve(for: key) {
            TranslationResult(text: "hello")
        }
        XCTAssertEqual(first?.text, "hello")
        try await waitForFile(fileURL)

        let reloaded = TranslationMemo(
            diskCacheURL: fileURL,
            diskSaveDebounce: .milliseconds(40)
        )
        try await waitForMemoHit(reloaded, key: key)
        let counter = OperationCounter()
        let second = try await reloaded.resolve(for: key) {
            _ = await counter.increment()
            return TranslationResult(text: "unexpected")
        }

        XCTAssertEqual(second?.text, "hello")
        let operations = await counter.value
        XCTAssertEqual(operations, 0)
    }

    func testOnlyPlainTextAndConfigurationTokenArePersisted()
        async throws
    {
        let directory = try makeTemporaryDirectory()
        let fileURL = makeCacheFileURL(in: directory)
        let memo = TranslationMemo(
            diskCacheURL: fileURL,
            diskSaveDebounce: .milliseconds(40)
        )
        let key = makeKey(
            text: "谢谢",
            configuration: "target=en|model=test|prompt=2"
        )

        _ = try await memo.resolve(for: key) {
            TranslationResult(
                options: [
                    TranslationOption(text: "thanks", score: 1),
                    TranslationOption(text: "thank you", score: 0.5),
                ]
            )
        }
        try await waitForFile(fileURL)

        let data = try Data(contentsOf: fileURL)
        let file = try JSONDecoder().decode(
            PersistedTranslationCacheFile.self,
            from: data
        )
        XCTAssertEqual(file.version, 1)
        XCTAssertEqual(file.entries.count, 1)
        let entry = try XCTUnwrap(file.entries.first)
        XCTAssertEqual(entry.text, "谢谢")
        XCTAssertEqual(entry.translation, "thanks")
        XCTAssertEqual(
            entry.configuration,
            "target=en|model=test|prompt=2"
        )
        XCTAssertEqual(entry.target, "en")
        XCTAssertEqual(entry.mode, "dictionaryFirst")
        XCTAssertFalse(entry.includesAlternatives)
    }

    func testClearRemovesPersistedFileSynchronously() async throws {
        let directory = try makeTemporaryDirectory()
        let fileURL = makeCacheFileURL(in: directory)
        let memo = TranslationMemo(
            diskCacheURL: fileURL,
            diskSaveDebounce: .milliseconds(40)
        )
        let key = makeKey(text: "再见")

        _ = try await memo.resolve(for: key) {
            TranslationResult(text: "goodbye")
        }
        try await waitForFile(fileURL)

        await memo.clear()

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fileURL.path),
            "clear() must remove the persisted file synchronously"
        )
        let afterClear = await memo.peek(for: key)
        XCTAssertNil(afterClear)
    }

    func testNilDiskURLDisablesDiskWrites() async throws {
        let directory = try makeTemporaryDirectory()
        let memo = TranslationMemo(
            diskCacheURL: nil,
            diskSaveDebounce: .milliseconds(40)
        )
        let key = makeKey(text: "测试")

        let result = try await memo.resolve(for: key) {
            TranslationResult(text: "test")
        }
        XCTAssertEqual(result?.text, "test")
        try await Task.sleep(for: .milliseconds(200))

        let directoryContents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        XCTAssertTrue(directoryContents.isEmpty)
    }

    func testDiskCapKeepsMostRecentEntries() async throws {
        let directory = try makeTemporaryDirectory()
        let fileURL = makeCacheFileURL(in: directory)
        let memo = TranslationMemo(
            diskCacheURL: fileURL,
            diskSaveDebounce: .milliseconds(40)
        )
        let total = TranslationMemo.diskCacheMaximumEntries + 20
        for index in 0..<total {
            let key = makeKey(text: "词\(index)")
            _ = try await memo.resolve(for: key) {
                TranslationResult(text: "word\(index)")
            }
        }
        try await waitForFile(fileURL, timeout: 5)

        let data = try Data(contentsOf: fileURL)
        let file = try JSONDecoder().decode(
            PersistedTranslationCacheFile.self,
            from: data
        )
        XCTAssertLessThanOrEqual(
            file.entries.count,
            TranslationMemo.diskCacheMaximumEntries
        )
        let persistedTexts = Set(file.entries.map(\.text))
        XCTAssertFalse(persistedTexts.contains("词0"))
        XCTAssertTrue(
            persistedTexts.contains("词\(total - 1)")
        )
    }

    func testDebouncedSaveWaitsBeforeWriting() async throws {
        let directory = try makeTemporaryDirectory()
        let fileURL = makeCacheFileURL(in: directory)
        let memo = TranslationMemo(
            diskCacheURL: fileURL,
            diskSaveDebounce: .milliseconds(400)
        )
        let key = makeKey(text: " debounce ")

        _ = try await memo.resolve(for: key) {
            TranslationResult(text: "debounce")
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fileURL.path),
            "Save must be debounced, not immediate"
        )
        try await waitForFile(fileURL, timeout: 3)
    }
}