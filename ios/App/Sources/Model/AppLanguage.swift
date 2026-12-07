import Foundation
import Observation
import os
import SwiftUI
import VibeTransport

/// The language the app is shown in: the system's, unless one is picked in the app's settings. Shared by the iOS and the Mac
/// app (the Mac project takes this file from here).
///
/// A pick applies at once, without a restart. That needs two things, because the usual calls read the language the process
/// started with and never look again:
/// - SwiftUI looks `Text` keys up in the `\.locale` of the environment, so every root view sets it (`appLanguage()`).
/// - A string made in code goes through `String(appLocalized:)`, which asks for this language. `String(localized:)` would not.
///
/// The pick is also written as the app's `AppleLanguages`, so from the next start the system's own parts of the app (its
/// menus, permission prompts, error texts) are in that language too.
@MainActor @Observable
final class AppLanguage {
    static let shared = AppLanguage()

    struct Option: Identifiable, Hashable, Sendable {
        let id: String
        /// In the language itself, so anyone finds theirs whatever the app is shown in.
        let name: String
    }

    /// Every language the app may be translated into (the 23 of the web app, with Chinese in both scripts). Only those the
    /// bundle has a translation for are offered (`offered`).
    nonisolated static let all: [Option] = [
        Option(id: "en", name: "English"),
        Option(id: "zh-Hans", name: "简体中文"),
        Option(id: "zh-Hant", name: "繁體中文"),
        Option(id: "ja", name: "日本語"),
        Option(id: "ko", name: "한국어"),
        Option(id: "de", name: "Deutsch"),
        Option(id: "es", name: "Español"),
        Option(id: "fr", name: "Français"),
        Option(id: "it", name: "Italiano"),
        Option(id: "pt", name: "Português"),
        Option(id: "nl", name: "Nederlands"),
        Option(id: "sv", name: "Svenska"),
        Option(id: "pl", name: "Polski"),
        Option(id: "ru", name: "Русский"),
        Option(id: "uk", name: "Українська"),
        Option(id: "tr", name: "Türkçe"),
        Option(id: "ar", name: "العربية"),
        Option(id: "he", name: "עברית"),
        Option(id: "fa", name: "فارسی"),
        Option(id: "hi", name: "हिन्दी"),
        Option(id: "th", name: "ไทย"),
        Option(id: "vi", name: "Tiếng Việt"),
        Option(id: "id", name: "Bahasa Indonesia"),
        Option(id: "ms", name: "Bahasa Melayu"),
    ]

    nonisolated static let choiceKey = "appLanguage"
    private nonisolated static let appleLanguagesKey = "AppleLanguages"

    /// The pick; nil follows the system.
    private(set) var choice: String?
    /// The language shown: the pick, or the first of the system's languages the app has.
    private(set) var code: String

    var locale: Locale { Self.locale(for: code) }
    var layoutDirection: LayoutDirection { Self.isRightToLeft(code) ? .rightToLeft : .leftToRight }

    /// The picked language's own name; nil when the app follows the system.
    var choiceName: String? { choice.flatMap(Self.name(of:)) }

    nonisolated static func name(of code: String) -> String? { all.first { $0.id == code }?.name }

    /// The languages offered in the settings, in the order of `all`.
    var offered: [Option] { Self.all.filter { Self.available.contains($0.id) } }

    private init() {
        let stored = Self.launchChoice
        choice = stored
        code = Self.resolve(stored)
    }

    /// Shows the app in `newChoice` (nil: the system's language) from now on.
    func pick(_ newChoice: String?) {
        let defaults = UserDefaults.standard
        if let newChoice {
            // The system's languages are kept from before the first pick: from now on `Locale.preferredLanguages` gives
            // the pick back.
            if choice == nil { defaults.set(Locale.preferredLanguages, forKey: Self.systemKey) }
            defaults.set(newChoice, forKey: Self.choiceKey)
            defaults.set([newChoice], forKey: Self.appleLanguagesKey)
        } else {
            defaults.removeObject(forKey: Self.choiceKey)
            defaults.removeObject(forKey: Self.appleLanguagesKey)
        }
        choice = newChoice
        code = Self.resolve(newChoice)
        let locale = Self.locale(for: code)
        Self.current.withLock { $0 = locale }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// The packages' texts (`AppText`) follow the app's language too. Called first thing at start.
    nonisolated static func handToPackages() {
        AppText.useLocale { currentLocale }
    }

    /// Posted after a pick, for what SwiftUI does not draw (AppKit menus, UIKit labels, window titles).
    nonisolated static let didChange = Notification.Name("AppLanguage.didChange")

    // MARK: - Shared with any thread

    private nonisolated static let systemKey = "appLanguage.systemLanguages"

    /// What `String(appLocalized:)` reads; it can be called off the main thread.
    /// Set from the stored pick on first use, so a string made off the main thread before `shared` exists is right too.
    private nonisolated static let current = OSAllocatedUnfairLock(initialState: locale(for: resolve(launchChoice)))

    nonisolated static var currentLocale: Locale { current.withLock { $0 } }

    /// The languages with a translation in the app (`en` is the source, so always there).
    nonisolated static var available: Set<String> { Set(Bundle.main.localizations).union(["en"]) }

    /// The app's own `AppleLanguages`, as saved: not a launch argument's, and not the copy every app shares (which
    /// `UserDefaults.standard` would fall back to).
    nonisolated static func ownAppleLanguages() -> [String]? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        return UserDefaults.standard.persistentDomain(forName: id)?[appleLanguagesKey] as? [String]
    }

    /// The pick at this start, settled with the system's own setting for this app. Both systems let a person choose the
    /// app's language in their settings too (iOS Settings › the app › Language, macOS Language & Region › Applications),
    /// which writes or removes the same `AppleLanguages`. When that no longer is the pick, the system's setting is the newer
    /// one and wins: the pick is dropped and the app follows the system, which includes that setting.
    nonisolated static let launchChoice: String? = {
        let defaults = UserDefaults.standard
        let settled = settle(stored: defaults.string(forKey: choiceKey), own: ownAppleLanguages(), available: available)
        if settled.choice == nil { defaults.removeObject(forKey: choiceKey) }
        if settled.removeOwn { defaults.removeObject(forKey: appleLanguagesKey) }
        if settled.choice == nil { defaults.set(Locale.preferredLanguages, forKey: systemKey) }
        return settled.choice
    }()

    /// `stored`: the pick; `own`: the app's saved `AppleLanguages`. `removeOwn` when it is the pick's and the pick is gone.
    nonisolated static func settle(stored: String?, own: [String]?, available: Set<String>) -> (choice: String?, removeOwn: Bool) {
        guard let stored else { return (nil, false) }
        guard own == [stored] else { return (nil, false) }
        return available.contains(stored) ? (stored, false) : (nil, true)
    }

    nonisolated static func resolve(_ choice: String?) -> String {
        if let choice, available.contains(choice) { return choice }
        return resolve(preferences: systemLanguages(), available: available)
    }

    /// The first of `preferences` the app has, in the way the system picks a bundle's language.
    nonisolated static func resolve(preferences: [String], available: Set<String>) -> String {
        Bundle.preferredLocalizations(from: all.map(\.id).filter(available.contains), forPreferences: preferences).first ?? "en"
    }

    /// The person's languages without this app's pick. While a pick is written as the app's `AppleLanguages`,
    /// `Locale.preferredLanguages` gives it back, and iOS lets an app read no other copy (the shared one reads as nil
    /// there), so they are kept from before the pick (`pick`) and from every start without one (`launchChoice`).
    nonisolated static func systemLanguages() -> [String] {
        let defaults = UserDefaults.standard
        guard let choice = defaults.string(forKey: choiceKey), ownAppleLanguages() == [choice] else { return Locale.preferredLanguages }
        return defaults.stringArray(forKey: systemKey) ?? Locale.preferredLanguages
    }

    /// The language with the person's region (and with it their formats for dates, numbers and the first weekday) kept.
    nonisolated static func locale(for code: String, base: Locale = .autoupdatingCurrent) -> Locale {
        var components = Locale.Components(locale: base)
        var language = Locale.Language.Components(identifier: code)
        language.region = components.languageComponents.region
        components.languageComponents = language
        return Locale(components: components)
    }

    nonisolated static func isRightToLeft(_ code: String) -> Bool {
        Locale.Language(identifier: code).characterDirection == .rightToLeft
    }
}

extension String {
    /// A string from the app's table, in the app's language (`AppLanguage`). Use this, not `String(localized:)`: that one
    /// keeps the language the app started in, so a language picked in the settings would not show until a restart.
    init(appLocalized resource: LocalizedStringResource) {
        var resource = resource
        resource.locale = AppLanguage.currentLocale
        // Made while SwiftUI draws a view: the view is drawn again when the language changes.
        if Thread.isMainThread { MainActor.assumeIsolated { @MainActor in _ = AppLanguage.shared.code } }
        self.init(localized: resource)
    }
}

extension View {
    /// The app's language and its writing direction, for a root view (each window, panel and hosting controller has one:
    /// the environment does not reach across them).
    func appLanguage() -> some View { modifier(AppLanguageRoot()) }

    /// Keeps left to right in a right-to-left language: for what shows another computer or code (a screen, a terminal, a
    /// diff), which is not mirrored with the app.
    func keepsLeftToRight() -> some View { environment(\.layoutDirection, .leftToRight) }
}

private struct AppLanguageRoot: ViewModifier {
    func body(content: Content) -> some View {
        let language = AppLanguage.shared
        content
            .environment(\.locale, language.locale)
            .environment(\.layoutDirection, language.layoutDirection)
    }
}
