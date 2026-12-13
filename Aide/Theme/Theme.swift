import SwiftUI
import UIKit

/// Every colour the app uses, in one place. The light theme is the palette from the owner's
/// earlier app; the dark theme is the same accent family lifted for dark surfaces. Each text and
/// background pair meets WCAG AA (4.5:1), which `ThemeTests` checks.
enum Palette {
    struct Colors {
        let background: UInt32
        let panel: UInt32
        let inputBackground: UInt32
        let inputBorder: UInt32
        let divider: UInt32
        let textPrimary: UInt32
        let textSecondary: UInt32
        /// The send and mic buttons.
        let accent: UInt32
        let accentDisabled: UInt32
        /// The owner's message bubbles and the listening mic, behind white.
        let accentStrong: UInt32
        let onAccent: UInt32
        let error: UInt32
        let noticeBackground: UInt32
    }

    static let light = Colors(
        background: 0xFFFFFF,
        panel: 0xF3F6FF,
        inputBackground: 0xF3F6FF,
        inputBorder: 0xC3C9DE,
        divider: 0xE4E7F2,
        textPrimary: 0x242428,
        textSecondary: 0x5E677A,
        accent: 0x524FB9,
        accentDisabled: 0x9290D0,
        accentStrong: 0x524FB9,
        onAccent: 0xFFFFFF,
        error: 0xB42318,
        noticeBackground: 0xFFE9D7
    )

    static let dark = Colors(
        background: 0x121218,
        panel: 0x1F1F29,
        inputBackground: 0x1F1F29,
        inputBorder: 0x6A6A80,
        divider: 0x2E2E3A,
        textPrimary: 0xECECF3,
        textSecondary: 0xA9AFC0,
        accent: 0x8F8CF2,
        accentDisabled: 0x4A4880,
        accentStrong: 0x4F4CB5,
        onAccent: 0xFFFFFF,
        error: 0xFF8A80,
        noticeBackground: 0x3D2A14
    )

    /// The text-on-background pairs that must be readable, as (text, background).
    static func textPairs(_ c: Colors) -> [(String, UInt32, UInt32)] {
        [
            ("primary on background", c.textPrimary, c.background),
            ("primary on panel", c.textPrimary, c.panel),
            ("primary in the message box", c.textPrimary, c.inputBackground),
            ("secondary on background", c.textSecondary, c.background),
            ("secondary on panel", c.textSecondary, c.panel),
            ("placeholder in the message box", c.textSecondary, c.inputBackground),
            ("owner bubble text", c.onAccent, c.accentStrong),
            ("accent on background", c.accent, c.background),
            ("accent in the message box", c.accent, c.inputBackground),
            ("error on background", c.error, c.background),
            ("notice text", c.textPrimary, c.noticeBackground),
        ]
    }
}

/// WCAG 2 contrast ratio between two sRGB colours.
enum Contrast {
    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func luminance(_ hex: UInt32) -> Double {
        func channel(_ value: UInt32) -> Double {
            let c = Double(value) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((hex >> 16) & 0xFF)
            + 0.7152 * channel((hex >> 8) & 0xFF)
            + 0.0722 * channel(hex & 0xFF)
    }
}

/// The colours as SwiftUI sees them, each following the light or dark appearance.
enum Theme {
    static let background = color(\.background)
    static let panel = color(\.panel)
    static let inputBackground = color(\.inputBackground)
    static let inputBorder = color(\.inputBorder)
    static let divider = color(\.divider)
    static let textPrimary = color(\.textPrimary)
    static let textSecondary = color(\.textSecondary)
    static let accent = color(\.accent)
    static let accentDisabled = color(\.accentDisabled)
    static let accentStrong = color(\.accentStrong)
    static let onAccent = color(\.onAccent)
    static let error = color(\.error)
    static let noticeBackground = color(\.noticeBackground)

    private static func color(_ role: KeyPath<Palette.Colors, UInt32>) -> Color {
        let light = Palette.light[keyPath: role]
        let dark = Palette.dark[keyPath: role]
        return Color(uiColor: UIColor { traits in
            uiColor(traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    private static func uiColor(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// Light, Dark or System, chosen from the top bar.
enum ThemeChoice: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    static let `default` = ThemeChoice.system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "System"
        }
    }

    var symbol: String {
        switch self {
        case .light: return "sun.max"
        case .dark: return "moon"
        case .system: return "circle.lefthalf.filled"
        }
    }

    /// What the app's windows are told to use; `.unspecified` follows the phone.
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return .unspecified
        }
    }
}
