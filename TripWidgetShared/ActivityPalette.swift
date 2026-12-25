import NotesCore
import SwiftUI
import WidgetKit

/// New activities receive the resolved window palette. Keep the optional dark
/// variant for decoding activities already running during an upgrade.
struct ActivityPalette: Codable, Hashable, Sendable {
    struct Variant: Codable, Hashable, Sendable {
        let background: UInt32
        let text: UInt32
        let secondary: UInt32
        let accent: UInt32

        // ActivityKit limits the combined attributes and state to 4 KB.
        private enum CodingKeys: String, CodingKey {
            case background = "b", text = "t", secondary = "s", accent = "a"
        }
    }

    let primary: Variant
    let dark: Variant?

    struct Colors {
        let background: Color
        let text: Color
        let secondary: Color
        let accent: Color
    }

    func variant(for scheme: ColorScheme) -> Variant {
        if scheme == .dark, let dark { return dark }
        return primary
    }

    func colors(for scheme: ColorScheme, island: Bool = false) -> Colors {
        let variant = variant(for: scheme)
        // The Dynamic Island is always black, including in Light mode.
        let background: UInt32 = island ? 0 : variant.background
        func color(_ value: UInt32) -> Color {
            Color(red: Double(value >> 16 & 255) / 255,
                  green: Double(value >> 8 & 255) / 255,
                  blue: Double(value & 255) / 255)
        }
        func readable(_ value: UInt32) -> Color {
            color(AppThemePalette.readableAccent(value, on: background))
        }
        return Colors(background: color(background),
                      text: island ? .white : readable(variant.text),
                      secondary: island ? .white.opacity(0.8) : readable(variant.secondary),
                      accent: readable(variant.accent))
    }

    // Compact presentations and the keyline are constructed outside a View.
    private struct IslandAccent: ShapeStyle, Hashable {
        let palette: ActivityPalette

        func resolve(in environment: EnvironmentValues) -> Color.Resolved {
            palette.colors(for: environment.colorScheme, island: true).accent.resolve(in: environment)
        }
    }

    var islandAccent: Color { Color(IslandAccent(palette: self)) }
}

@available(macOS 27.3, *)
struct ActivityCardStyle: ViewModifier {
    let palette: ActivityPalette
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let colors = palette.colors(for: scheme)
        content
            .foregroundStyle(colors.text)
            .activityBackgroundTint(colors.background)
            .activitySystemActionForegroundColor(colors.text)
    }
}
