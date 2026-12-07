import Foundation
import os

/// Text a package shows, from the app's string catalog (the main bundle's) in the app's language. The packages cannot see
/// the app's language setting, so the app hands it over once at start (`AppText.useLocale`); `String(localized:)` would keep
/// the language the app started in after a language is picked in the app. Without the app (tests, tools) it is the system's.
public enum AppText {
    private static let source = OSAllocatedUnfairLock<@Sendable () -> Locale>(initialState: { Locale.current })

    /// Called by the app at start with where its language is read (it may change while the app runs).
    public static func useLocale(_ locale: @escaping @Sendable () -> Locale) {
        source.withLock { $0 = locale }
    }

    public static var locale: Locale { source.withLock { $0 }() }

    public static func string(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource)
    }
}
