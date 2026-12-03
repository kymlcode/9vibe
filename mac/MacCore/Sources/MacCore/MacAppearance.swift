import Foundation
import Observation

public struct DesktopTheme: Codable, Identifiable, Equatable {
    public let id: String
    public var name: String
    public var light: [String: String]
    public var dark: [String: String]

    public static let library: [DesktopTheme] = {
        guard let url = Bundle.module.url(forResource: "Themes", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let themes = try? JSONDecoder().decode([DesktopTheme].self, from: data), !themes.isEmpty
        else { preconditionFailure("Missing bundled desktop themes") }
        return themes
    }()
}

public enum DesktopColorMode: String, Codable, CaseIterable {
    case system, light, dark
}

public struct AppearancePreferences: Codable, Equatable {
    public var mode: DesktopColorMode = .system
    public var lightTheme = "t3-code"
    public var darkTheme = "t3-code"
    public var contrast = 100.0
    public var glassOpacity = 80.0
    public var chatWidth = "comfortable"
    public var panelDuration = 0.0
    public var terminalSize = 12.5
    public var terminalFamily = ""
    public init() {}
}

@Observable public final class MacAppearance {
    public static let shared = MacAppearance()
    private let defaults: UserDefaults
    private static let key = "workbench.appearance.v1"
    public var preferences: AppearancePreferences {
        didSet {
            if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: Self.key) }
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferences = defaults.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode(AppearancePreferences.self, from: $0)
        } ?? AppearancePreferences()
    }

    public func theme(dark: Bool) -> DesktopTheme {
        let id = dark ? preferences.darkTheme : preferences.lightTheme
        return DesktopTheme.library.first { $0.id == id } ?? DesktopTheme.library[0]
    }

    public func select(_ theme: DesktopTheme, for mode: DesktopColorMode) {
        if mode != .dark { preferences.lightTheme = theme.id }
        if mode != .light { preferences.darkTheme = theme.id }
    }
}
