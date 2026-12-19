// Languages.
//
// The texts are in Resources/<language>.lproj/Localizable.strings, keyed by the
// English text in the source. SwiftUI looks its own literals up there; a plain
// String goes through L("…"). The `ntfsrw` command translates its own messages
// (share/locale/<language>.txt) and is told which language the app is showing.
//
// To add a language: add its .lproj folder and its share/locale file, and a line
// in `Language.all`. tests/localization.sh checks that nothing is missing.

import AppKit

/// The text in the language the app is showing.
func L(_ text: String.LocalizationValue) -> String { String(localized: text) }

enum Language {
    /// What the picker in Settings offers: the code macOS uses, and the language's own name.
    static let all: [(code: String, name: String)] = [("en", "English"), ("zh-Hans", "简体中文")]

    static let key = "language"         // "" = follow macOS; also read by the ntfsrw command

    /// The language the app is showing right now.
    static var current: String { Bundle.main.preferredLocalizations.first ?? "en" }

    /// Remember the choice ("" = follow macOS). The windows change when the app is opened again.
    static func choose(_ code: String) {
        let defaults = UserDefaults.standard
        defaults.set(code, forKey: key)
        if code.isEmpty { defaults.removeObject(forKey: "AppleLanguages") }
        else { defaults.set([code], forKey: "AppleLanguages") }
    }

    /// Open the app again so that the new language shows.
    static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
