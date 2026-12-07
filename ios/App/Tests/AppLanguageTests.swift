import XCTest
import VibeTransport
@testable import VibeApp

/// The language picked in the app (`AppLanguage`): the parts that do not need the settings or a restart.
final class AppLanguageTests: XCTestCase {
    func testTheLocaleKeepsThePersonsRegion() {
        let english = AppLanguage.locale(for: "en", base: Locale(identifier: "zh_CN"))
        XCTAssertEqual(english.language.languageCode, .english)
        XCTAssertEqual(english.region, .chinaMainland, "dates, numbers and the first weekday stay the person's")

        let chinese = AppLanguage.locale(for: "zh-Hans", base: Locale(identifier: "en_GB"))
        XCTAssertEqual(chinese.language.languageCode, .chinese)
        XCTAssertEqual(chinese.language.script, .hanSimplified)
        XCTAssertEqual(chinese.region, .unitedKingdom)
    }

    /// A locale with a region still finds the language's table (`zh-Hans` in GB is `zh-Hans.lproj`).
    func testALocaleWithARegionFindsTheTranslation() {
        func text(_ code: String, region: String) -> String {
            var resource = LocalizedStringResource("Language")
            resource.locale = AppLanguage.locale(for: code, base: Locale(identifier: "xx_\(region)"))
            return String(localized: resource)
        }
        XCTAssertEqual(text("zh-Hans", region: "GB"), "语言")
        XCTAssertEqual(text("zh-Hans", region: "US"), "语言")
        XCTAssertEqual(text("en", region: "CN"), "Language")
    }

    func testThePackagesFollowTheLocaleTheyAreGiven() {
        AppText.useLocale { AppLanguage.locale(for: "zh-Hans", base: Locale(identifier: "en_US")) }
        defer { AppLanguage.handToPackages() }
        XCTAssertEqual(AppText.string("Language"), "语言")
    }

    func testRightToLeftLanguages() {
        for code in ["ar", "he", "fa"] { XCTAssertTrue(AppLanguage.isRightToLeft(code), code) }
        for code in ["en", "zh-Hans", "ja", "ru", "hi"] { XCTAssertFalse(AppLanguage.isRightToLeft(code), code) }
    }

    /// The system's own per-app language setting writes the same `AppleLanguages`; when it no longer is the pick it wins.
    func testThePickIsSettledWithTheSystemsSetting() {
        let available: Set<String> = ["en", "zh-Hans"]
        XCTAssertEqual(AppLanguage.settle(stored: nil, own: nil, available: available).choice, nil)
        XCTAssertEqual(AppLanguage.settle(stored: nil, own: ["en"], available: available).choice, nil, "set in the system only")

        let kept = AppLanguage.settle(stored: "zh-Hans", own: ["zh-Hans"], available: available)
        XCTAssertEqual(kept.choice, "zh-Hans")
        XCTAssertFalse(kept.removeOwn)

        let changedInSettings = AppLanguage.settle(stored: "zh-Hans", own: ["en"], available: available)
        XCTAssertNil(changedInSettings.choice)
        XCTAssertFalse(changedInSettings.removeOwn, "the system's setting stays")

        let clearedInSettings = AppLanguage.settle(stored: "zh-Hans", own: nil, available: available)
        XCTAssertNil(clearedInSettings.choice)

        let noLongerTranslated = AppLanguage.settle(stored: "de", own: ["de"], available: available)
        XCTAssertNil(noLongerTranslated.choice)
        XCTAssertTrue(noLongerTranslated.removeOwn, "the app's own copy of a pick that is gone is taken away")
    }

    func testTheSystemsFirstLanguageTheAppHasIsShown() {
        let available: Set<String> = ["en", "zh-Hans"]
        XCTAssertEqual(AppLanguage.resolve(preferences: ["ja", "zh-Hans-CN", "en"], available: available), "zh-Hans")
        XCTAssertEqual(AppLanguage.resolve(preferences: ["en-GB", "zh-Hans"], available: available), "en")
        XCTAssertEqual(AppLanguage.resolve(preferences: ["fr"], available: available), "en")
        XCTAssertEqual(AppLanguage.resolve(preferences: ["de-AT", "en"], available: available.union(["de"])), "de")
    }

    func testEveryLanguageHasItsOwnName() {
        XCTAssertEqual(Set(AppLanguage.all.map(\.id)).count, AppLanguage.all.count)
        XCTAssertEqual(AppLanguage.all.count, 24)
        XCTAssertEqual(AppLanguage.name(of: "ja"), "日本語")
        XCTAssertNil(AppLanguage.name(of: "xx"))
    }
}
