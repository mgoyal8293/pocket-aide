import UIKit
import XCTest
@testable import Aide

final class ThemeTests: XCTestCase {
    func testEveryTextPairMeetsAAInBothThemes() {
        for (name, palette) in [("light", Palette.light), ("dark", Palette.dark)] {
            for (pair, text, background) in Palette.textPairs(palette) {
                let ratio = Contrast.ratio(text, background)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name): \(pair) is \(ratio):1")
            }
        }
    }

    func testContrastMatchesKnownValues() {
        XCTAssertEqual(Contrast.ratio(0x000000, 0xFFFFFF), 21, accuracy: 0.01)
        XCTAssertEqual(Contrast.ratio(0xFFFFFF, 0x524FB9), 6.61, accuracy: 0.01)
    }

    func testLightThemeUsesTheAccent() {
        XCTAssertEqual(Palette.light.accent, 0x524FB9)
        XCTAssertEqual(Palette.light.accentStrong, 0x524FB9)
    }

    @MainActor
    func testThemeDefaultsToSystemAndIsRemembered() {
        let suite = "ThemeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(Preferences(defaults: defaults).theme, .system)
        Preferences(defaults: defaults).setTheme(.dark)
        XCTAssertEqual(Preferences(defaults: defaults).theme, .dark)
        Preferences(defaults: defaults).setTheme(.light)
        XCTAssertEqual(Preferences(defaults: defaults).theme, .light)
    }

    func testThreeChoicesMapToWindowStyles() {
        XCTAssertEqual(ThemeChoice.allCases.map(\.title), ["Light", "Dark", "System"])
        XCTAssertEqual(ThemeChoice.light.interfaceStyle, .light)
        XCTAssertEqual(ThemeChoice.dark.interfaceStyle, .dark)
        XCTAssertEqual(ThemeChoice.system.interfaceStyle, .unspecified)
    }
}
