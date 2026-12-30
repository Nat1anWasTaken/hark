import Foundation
import HarkConfig
import Hotkeys
import Launch
import Observation

/// The settings in use. Changes are saved as they're made.
@Observable
final class SettingsModel {
    var settings: AppSettings { didSet { if settings != oldValue { save(); if settings.shortcuts != oldValue.shortcuts { applyShortcuts() } } } }
    /// Why the last change couldn't be saved.
    private(set) var problem: String?
    /// What's wrong with the shortcuts, if anything.
    private(set) var shortcutProblems: [ShortcutProblem] = []
    var history = PromptHistory()
    @ObservationIgnored let profiles = ProfileStore()
    @ObservationIgnored let shortcutCenter = ShortcutCenter()
    /// Run a prompt with a profile that may not be saved yet.
    @ObservationIgnored var tryOut: (Profile) -> Void = { _ in }

    /// Whatever else was made from the prompts has to go too.
    @ObservationIgnored var onHistoryCleared: () -> Void = {}

    /// Set when the file on disk must not be written over.
    @ObservationIgnored private let blocked: String?

    init() {
        (settings, blocked) = AppSettings.load()
        problem = blocked
    }

    /// Start using the shortcuts as they are now.
    func applyShortcuts() { shortcutProblems = shortcutCenter.set(settings.shortcuts) }

    private func save() {
        guard blocked == nil else { return }
        do {
            try settings.save()
            problem = nil
        } catch {
            problem = "無法儲存設定：\(error.localizedDescription)"
        }
    }
}
