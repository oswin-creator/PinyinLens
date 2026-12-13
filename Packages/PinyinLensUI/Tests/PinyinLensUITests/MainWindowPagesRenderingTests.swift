import AppKit
import PinyinLensPlugins
import SwiftUI
import XCTest

@testable import PinyinLensUI

final class MainWindowPagesRenderingTests: XCTestCase {
    @MainActor
    func testTranslationPageRendersAcrossAppearancesAndWidths()
        throws
    {
        _ = NSApplication.shared
        let (model, defaults, suite, root) = try makeModel()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        model.accessibilityGranted = true
        model.isMonitoring = true

        try renderPage(
            TranslationPage(model: model),
            widths: [729, 1_000]
        )
    }

    @MainActor
    func testTranslationPageRendersWithoutPermission() throws {
        _ = NSApplication.shared
        let (model, defaults, suite, root) = try makeModel()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        model.accessibilityGranted = false

        try renderPage(
            TranslationPage(model: model),
            widths: [729]
        )
    }

    @MainActor
    func testExtensionsAndInputMethodPagesRender() throws {
        _ = NSApplication.shared
        let (model, defaults, suite, root) = try makeModel()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }

        let pluginTab = Binding(
            get: { PluginTab.translation },
            set: { _ in }
        )
        try renderPage(
            ExtensionsPage(model: model, pluginTab: pluginTab),
            widths: [760]
        )
        try renderPage(
            InputMethodsPage(model: model),
            widths: [760]
        )
    }

    @MainActor
    func testDisplayPageWithModelRenders() throws {
        _ = NSApplication.shared
        let (model, defaults, suite, root) = try makeModel()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }

        let hostingView = NSHostingView(
            rootView: DisplayPage(model: model)
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 760, height: 900)
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(hostingView.fittingSize.height, 0)
    }

    @MainActor
    private func renderPage(
        _ page: some View,
        widths: [CGFloat]
    ) throws {
        for colorScheme in [ColorScheme.light, .dark] {
            let hostingView = NSHostingView(
                rootView: page.environment(\.colorScheme, colorScheme)
            )
            hostingView.appearance = NSAppearance(
                named: colorScheme == .dark ? .darkAqua : .aqua
            )
            for width in widths {
                hostingView.frame = NSRect(
                    x: 0,
                    y: 0,
                    width: width,
                    height: 1_200
                )
                hostingView.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(
                    hostingView.bitmapImageRepForCachingDisplay(
                        in: hostingView.bounds
                    )
                )
                hostingView.cacheDisplay(
                    in: hostingView.bounds,
                    to: bitmap
                )
                XCTAssertGreaterThan(
                    hostingView.fittingSize.height,
                    0
                )
                XCTAssertGreaterThan(bitmap.pixelsWide, 0)
                XCTAssertGreaterThan(bitmap.pixelsHigh, 0)
            }
        }
    }

    @MainActor
    private func makeModel() throws
        -> (MainWindowModel, UserDefaults, String, URL)
    {
        let suite = "MainWindowPagesRenderingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(suite, isDirectory: true)
        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil,
            defaults: defaults
        )
        return (model, defaults, suite, root)
    }
}