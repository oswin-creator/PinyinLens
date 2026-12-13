import Foundation
import PinyinLensCore
import PinyinLensMac
import PinyinLensUI

@MainActor
final class AppWindowPreferencesContext {
    weak var windowModel: MainWindowModel?
    var updateStatusItemVisibility: (() -> Void)?
    var updateActivationPolicy: (() -> Void)?

    private let environment: AppEnvironment
    private let hud: HUDController
    private let translationChoiceShortcutCoordinator: TranslationChoiceShortcutCoordinator
    private let translationSpeechShortcutCoordinator: TranslationChoiceShortcutCoordinator
    private let translationSpeechController: TranslationSpeechController
    private let translationAutoSpeechScheduler: TranslationAutoSpeechScheduler

    init(
        environment: AppEnvironment,
        hud: HUDController,
        translationChoiceShortcutCoordinator:
            TranslationChoiceShortcutCoordinator,
        translationSpeechShortcutCoordinator:
            TranslationChoiceShortcutCoordinator,
        translationSpeechController: TranslationSpeechController,
        translationAutoSpeechScheduler: TranslationAutoSpeechScheduler
    ) {
        self.environment = environment
        self.hud = hud
        self.translationChoiceShortcutCoordinator =
            translationChoiceShortcutCoordinator
        self.translationSpeechShortcutCoordinator =
            translationSpeechShortcutCoordinator
        self.translationSpeechController = translationSpeechController
        self.translationAutoSpeechScheduler = translationAutoSpeechScheduler
    }

    func configure() {
        guard let windowModel else { return }
        windowModel.generalPreferences.shortcutAvailabilityCheck = {
            shortcut in
            TranslationChoiceHotKeyProbe.canRegister(
                modifiers: shortcut.modifiers
            )
        }
        environment.systemTranslationCoordinator.onAvailabilityChange = {
            [weak self] direction, availability in
            guard let self, let windowModel = self.windowModel else {
                return
            }
            let currentDirection = TranslationDirection(
                target: windowModel.translationTarget
            )
            guard direction == currentDirection else { return }
            windowModel.updateSystemTranslationAvailability(availability)
        }
        windowModel.displayPreferences.candidateDwellDurationDidChange = {
            [weak self] duration in
            guard let self, let windowModel = self.windowModel else { return }
            let effective: TimeInterval
            switch windowModel.activeModelID {
            case OnlineTranslationProvider.google.rawValue,
                OnlineTranslationProvider.index.rawValue:
                effective = max(duration, 0.22)
            default:
                effective = duration
            }
            Task {
                await self.environment.monitoring.setCandidateDwellDuration(
                    effective
                )
            }
        }
        windowModel.displayPreferences
            .enablesCommittedWordTranslationDidChange = {
            [weak self] enabled in
            guard let self else { return }
            Task {
                await self.environment.monitoring
                    .setCommittedWordTranslationEnabled(enabled)
            }
        }
        windowModel.displayPreferences.keepsCommittedWordCardsDidChange = {
            _ in
            // The committed-word card queue reads this preference on every
            // card upsert (HUDEventCoordinator passes the current value to
            // HUDController.upsertCommittedCard), so toggling the switch
            // takes effect with the next committed word without a
            // proactive HUD push.
        }
        windowModel.displayPreferences.hudHorizontalOffsetDidChange = {
            [weak self] offset in
            self?.hud.setHorizontalOffset(CGFloat(offset))
        }
        windowModel.displayPreferences.translationScopeDidChange = {
            [weak self] scope in
            guard let self else { return }
            Task {
                await self.environment.monitoring.setTranslationScope(scope)
            }
        }
        windowModel.displayPreferences.showsPartsOfSpeechDidChange = {
            [weak self] enabled in
            guard let self else { return }
            Task {
                await self.environment.monitoring.setShowsPartsOfSpeech(
                    enabled
                )
            }
        }
        windowModel.displayPreferences.maximumTranslationCountDidChange = {
            [weak self] count in
            guard let self else { return }
            Task {
                await self.environment.monitoring
                    .setMaximumTranslationCount(count)
            }
        }
        windowModel.generalPreferences.insertionShortcutDidChange = {
            [weak self] shortcut in
            guard let self else { return }
            if let shortcut {
                self.translationChoiceShortcutCoordinator.updateShortcut(
                    shortcut
                )
                self.translationChoiceShortcutCoordinator.setEnabled(true)
            } else {
                self.translationChoiceShortcutCoordinator.setEnabled(false)
            }
        }
        windowModel.generalPreferences.speechShortcutDidChange = {
            [weak self] shortcut in
            guard let self else { return }
            if let shortcut {
                self.translationSpeechShortcutCoordinator.updateShortcut(
                    shortcut
                )
                self.translationSpeechShortcutCoordinator.setEnabled(true)
            } else {
                self.translationSpeechShortcutCoordinator.setEnabled(false)
                self.translationSpeechController.stopManual()
            }
        }
        windowModel.generalPreferences.speechAccentDidChange = {
            [weak self] _ in
            self?.translationSpeechController.stop()
        }
        windowModel.generalPreferences.speechVoiceDidChange = {
            [weak self] in
            self?.translationSpeechController.stop()
        }
        windowModel.generalPreferences.speechRateDidChange = {
            [weak self] _ in
            self?.translationSpeechController.stop()
        }
        windowModel.generalPreferences.autoSpeechEnabledDidChange = {
            [weak self] enabled in
            guard let self, !enabled else { return }
            self.translationAutoSpeechScheduler.cancel()
            self.translationSpeechController.stopAutomatic()
        }
        windowModel.generalPreferences.autoSpeechDelayDidChange = {
            [weak self] delay in
            self?.translationAutoSpeechScheduler.setDelay(delay)
        }
        windowModel.generalPreferences.menuBarIconVisibilityDidChange = {
            [weak self] _ in
            self?.updateStatusItemVisibility?()
        }
        windowModel.generalPreferences.dockIconVisibilityDidChange = {
            [weak self] _ in
            self?.updateActivationPolicy?()
        }
    }
}
