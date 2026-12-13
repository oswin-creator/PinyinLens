import AppKit
import Sparkle

extension AppDelegate {
    @objc func checkForUpdates() {
        updaterController.checkForUpdates(nil)
    }
}
