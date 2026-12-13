import AppKit
import PinyinLensPlugins
import XCTest

@testable import PinyinLensUI

final class MainWindowControllerTests: XCTestCase {
    @MainActor
    func testWindowSizeCannotCollapseBelowMinimum() {
        let clamped = MainWindowController.clampedWindowSize(
            NSSize(width: 578, height: 660)
        )

        XCTAssertEqual(clamped.width, 760)
        XCTAssertEqual(clamped.height, 660)
    }

    @MainActor
    func testDefaultWindowSizeIsCompact() {
        XCTAssertEqual(
            MainWindowController.defaultWindowSize,
            NSSize(width: 820, height: 600)
        )
        XCTAssertEqual(
            MainWindowController.minimumWindowSize,
            NSSize(width: 760, height: 540)
        )
    }

    @MainActor
    func testControllerOpensWithCompactDefaultWindow() throws {
        let suiteName = "PinyinLensUITests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "MainWindowControllerTests-\(UUID().uuidString)",
                isDirectory: true
            )
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }
        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil,
            defaults: defaults
        )

        let controller = MainWindowController(model: model)

        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.frame.size.width, 820)
        XCTAssertGreaterThanOrEqual(window.frame.size.height, 600)
        XCTAssertEqual(window.minSize.width, 760)
        XCTAssertGreaterThanOrEqual(window.minSize.height, 540)
    }
}