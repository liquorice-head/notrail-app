import Foundation

/// The built-in themes share the same semantic colors across Apple platforms.
public struct AppThemePalette: Identifiable, Equatable, Sendable {
    public enum Role: CaseIterable, Sendable {
        case action, navigation, link, completion, metadata, destructive, text, secondaryText
    }
    public let id: String
    public let name: String
    public let isDark: Bool
    public let background: UInt32
    public let surface: UInt32
    private let text: UInt32
    private let secondaryText: UInt32
    private let action: UInt32
    private let navigation: UInt32
    private let link: UInt32
    private let completion: UInt32
    private let metadata: UInt32
    private let destructive: UInt32

    public func color(for role: Role, on background: UInt32? = nil) -> UInt32? {
        let value = switch role {
        case .action: action
        case .navigation: navigation
        case .link: link
        case .completion: completion
        case .metadata: metadata
        case .destructive: destructive
        case .text: text
        case .secondaryText: secondaryText
        }
        // A folder or note can use a different background from this palette.
        if let background, Self.contrast(value, background) < 4.5 { return nil }
        return value
    }

    public static func contrastingMonochrome(on background: UInt32) -> UInt32 {
        contrast(0, background) >= contrast(0xFF_FFFF, background) ? 0 : 0xFF_FFFF
    }

    /// The caret and selection outline are non-text indicators. Keep readable accent overrides.
    public static func editingAccent(_ accent: UInt32, on background: UInt32) -> UInt32 {
        contrast(accent, background) >= 3 ? accent : contrastingMonochrome(on: background)
    }

    /// Blend toward the more legible endpoint only when the original text color needs it.
    public static func readableAccent(_ accent: UInt32, on background: UInt32) -> UInt32 {
        if contrast(accent, background) >= 4.5 { return accent }
        let endpoint = contrastingMonochrome(on: background)
        for step in 1...100 {
            func channel(_ shift: UInt32) -> UInt32 {
                let from = Double(accent >> shift & 255)
                let to = Double(endpoint >> shift & 255)
                return UInt32((from + (to - from) * Double(step) / 100).rounded())
            }
            let adjusted = channel(16) << 16 | channel(8) << 8 | channel(0)
            if contrast(adjusted, background) >= 4.5 { return adjusted }
        }
        return endpoint
    }

    private static func contrast(_ foreground: UInt32, _ background: UInt32) -> Double {
        func luminance(_ color: UInt32) -> Double {
            func component(_ shift: UInt32) -> Double {
                let value = Double((color >> shift) & 255) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * component(16) + 0.7152 * component(8) + 0.0722 * component(0)
        }
        let foreground = luminance(foreground)
        let background = luminance(background)
        return (max(foreground, background) + 0.05) / (min(foreground, background) + 0.05)
    }

    public static let all: [Self] = [
        Self(
            id: "rhythm", name: "Rhythm", isDark: true,
            background: 0x17181A, surface: 0x26272B, text: 0xFFF9F0, secondaryText: 0xBEC0C2,
            action: 0xFFAA68, navigation: 0xFFAA68, link: 0xAFDFBD, completion: 0xAFDFBD,
            metadata: 0xFFDC83, destructive: 0xFF9292
        ),
        Self(
            id: "beside", name: "Beside", isDark: false,
            background: 0xEFEDEF, surface: 0xFFFFFF, text: 0x231D30, secondaryText: 0x635B70,
            action: 0x5432A2, navigation: 0x5432A2, link: 0x4C3898, completion: 0x476513,
            metadata: 0x754496, destructive: 0xAB392A
        ),
        Self(
            id: "dracula", name: "Dracula", isDark: true,
            background: 0x282A36, surface: 0x353746, text: 0xF8F8F2, secondaryText: 0xB8BED7,
            action: 0xBD93F9, navigation: 0x50FA7B, link: 0x8BE9FD, completion: 0xF1FA8C,
            metadata: 0xFF79C6, destructive: 0xFF7777
        ),
        Self(
            id: "tokyo-night", name: "Tokyo Night", isDark: true,
            background: 0x1A1B26, surface: 0x25273B, text: 0xD3DCFF, secondaryText: 0xA0AED9,
            action: 0xBB9AF7, navigation: 0x7DCFFF, link: 0x91AFFF, completion: 0x9ECE6A,
            metadata: 0xE0AF68, destructive: 0xFF8A9F
        ),
        Self(
            id: "nord", name: "Nord", isDark: true,
            background: 0x2E3440, surface: 0x3B4252, text: 0xECEFF4, secondaryText: 0xBAC6D8,
            action: 0xB8CFEB, navigation: 0x8FBCBB, link: 0x88C0D0, completion: 0xA3BE8C,
            metadata: 0xEBCB8B, destructive: 0xFF9DA6
        ),
        Self(
            id: "catppuccin-mocha", name: "Catppuccin Mocha", isDark: true,
            background: 0x1E1E2E, surface: 0x2D2E42, text: 0xCDD6F4, secondaryText: 0xA6ADC8,
            action: 0xCBA6F7, navigation: 0xF5C2E7, link: 0x89B4FA, completion: 0xA6E3A1,
            metadata: 0xFAB387, destructive: 0xF38BA8
        ),
        Self(
            id: "rose-pine", name: "Rosé Pine", isDark: true,
            background: 0x191724, surface: 0x262338, text: 0xE0DEF4, secondaryText: 0xADA7C5,
            action: 0xEBBCBA, navigation: 0xC4A7E7, link: 0x9CCFD8, completion: 0xACD5A8,
            metadata: 0xF6C177, destructive: 0xEB8FA9
        ),
        Self(
            id: "gruvbox", name: "Gruvbox", isDark: true,
            background: 0x282828, surface: 0x3C3836, text: 0xEBDBB2, secondaryText: 0xBDAE93,
            action: 0xFABD2F, navigation: 0x8EC07C, link: 0x93C1BA, completion: 0xB8BB26,
            metadata: 0xE396AC, destructive: 0xFB806F
        ),
        Self(
            id: "everforest", name: "Everforest", isDark: true,
            background: 0x252E2B, surface: 0x303A35, text: 0xD3C6AA, secondaryText: 0xA7B59D,
            action: 0xA7C080, navigation: 0x83C092, link: 0x9AC6D0, completion: 0xCAD598,
            metadata: 0xDBBC7F, destructive: 0xEF9B9A
        ),
        Self(
            id: "solarized-night", name: "Solarized Night", isDark: true,
            background: 0x002B36, surface: 0x073642, text: 0xEEE8D5, secondaryText: 0xA5B6B5,
            action: 0xE9B85C, navigation: 0x68CBC2, link: 0x78BEFC, completion: 0xA9BF5C,
            metadata: 0xC9ADF6, destructive: 0xFF948A
        ),
        Self(
            id: "one-dark", name: "One Dark", isDark: true,
            background: 0x21252B, surface: 0x2C313A, text: 0xDFE5EF, secondaryText: 0xADB9CB,
            action: 0x80BCF8, navigation: 0xCF9CF2, link: 0x75D0DF, completion: 0xA5D382,
            metadata: 0xE8BB81, destructive: 0xF7949E
        ),
        Self(
            id: "forest-ink", name: "Forest Ink", isDark: true,
            background: 0x0E211B, surface: 0x183128, text: 0xDCF0DB, secondaryText: 0xA8C4AE,
            action: 0xC2D479, navigation: 0x76DEB0, link: 0x89D9F0, completion: 0xA1E386,
            metadata: 0xF3C08E, destructive: 0xF49AA0
        ),
        Self(
            id: "oxblood", name: "Oxblood", isDark: true,
            background: 0x24161B, surface: 0x36232B, text: 0xFAE8DF, secondaryText: 0xD0AEB6,
            action: 0xF4AA93, navigation: 0xF0CC82, link: 0xC4B0EA, completion: 0xAED29A,
            metadata: 0xE794BF, destructive: 0xF48C98
        ),
        Self(
            id: "blueprint", name: "Blueprint", isDark: true,
            background: 0x0C1D32, surface: 0x162B46, text: 0xE1EEFF, secondaryText: 0xAABED9,
            action: 0x84C2FF, navigation: 0x75DEC9, link: 0xBDB8FF, completion: 0xAACF83,
            metadata: 0xF6C987, destructive: 0xF19FAC
        ),
        Self(
            id: "catppuccin-latte", name: "Catppuccin Latte", isDark: false,
            background: 0xEFF1F5, surface: 0xE6E9EF, text: 0x35394E, secondaryText: 0x5C5F77,
            action: 0x7329AB, navigation: 0xA72367, link: 0x1856B8, completion: 0x336A20,
            metadata: 0x885116, destructive: 0xAB193F
        ),
        Self(
            id: "rose-pine-dawn", name: "Rosé Pine Dawn", isDark: false,
            background: 0xFAF4ED, surface: 0xF2E8E9, text: 0x403C57, secondaryText: 0x655A70,
            action: 0x88415E, navigation: 0x6C4585, link: 0x24596A, completion: 0x416344,
            metadata: 0x815114, destructive: 0xA32E51
        ),
        Self(
            id: "solarized-paper", name: "Solarized Paper", isDark: false,
            background: 0xFDF6E3, surface: 0xF0E8D2, text: 0x354951, secondaryText: 0x526668,
            action: 0x805600, navigation: 0x00665C, link: 0x135D95, completion: 0x4B6111,
            metadata: 0x6E4E9E, destructive: 0xA42F32
        ),
        Self(
            id: "linen", name: "Linen", isDark: false,
            background: 0xF9F6EE, surface: 0xF1EADA, text: 0x362F29, secondaryText: 0x63594E,
            action: 0x944333, navigation: 0x5B4A87, link: 0x225D80, completion: 0x3D6532,
            metadata: 0x795022, destructive: 0xA6233D
        ),
        Self(
            id: "glacier", name: "Glacier", isDark: false,
            background: 0xF1F7FA, surface: 0xE1EDF5, text: 0x193047, secondaryText: 0x425F76,
            action: 0x26529B, navigation: 0x006358, link: 0x714487, completion: 0x356523,
            metadata: 0x7A4718, destructive: 0xA42B45
        ),
        Self(
            id: "pistachio", name: "Pistachio", isDark: false,
            background: 0xF2F6E9, surface: 0xE4ECD8, text: 0x253628, secondaryText: 0x506449,
            action: 0x44661D, navigation: 0x0E6359, link: 0x285C91, completion: 0x276931,
            metadata: 0x7E4A20, destructive: 0xA42543
        ),
        Self(
            id: "alucard", name: "Alucard", isDark: false,
            background: 0xFFFBEB, surface: 0xF4EDDA, text: 0x1F1F1F, secondaryText: 0x615A59,
            action: 0x644AC9, navigation: 0x14710A, link: 0x036A96, completion: 0x756015,
            metadata: 0xA3144D, destructive: 0xB82E22
        ),
        Self(
            id: "terracotta", name: "Terracotta", isDark: false,
            background: 0xFFF4EC, surface: 0xF5E5DA, text: 0x42322E, secondaryText: 0x6F574F,
            action: 0x963E2C, navigation: 0x684487, link: 0x235C77, completion: 0x3F6137,
            metadata: 0x805316, destructive: 0xA62C46
        )
    ]
}
