import NotesCore
import SwiftUI

extension ActivityPalette {
    @MainActor static func make(_ appearance: LibraryAppearance, systemDark: Bool) -> Self {
        let override = Palette.color(appearance.accent)
        func variant(dark: Bool) -> Variant {
            let choice = dark ? appearance.darkAppearance : appearance.lightAppearance
            let surfaces = AppAppearanceChoice.resolve(choice, dark: dark).palette
            var environment = EnvironmentValues()
            environment.colorScheme = dark ? .dark : .light
            func rgb(_ color: Color) -> UInt32 {
                let value = color.resolve(in: environment)
                func byte(_ component: Float) -> UInt32 { UInt32((min(1, max(0, component)) * 255).rounded()) }
                return byte(value.red) << 16 | byte(value.green) << 8 | byte(value.blue)
            }
            let background = rgb(surfaces.workspace)
            let text = surfaces.color(for: .text).map(rgb) ?? AppThemePalette.contrastingMonochrome(on: background)
            return Variant(background: background, text: text,
                           secondary: rgb(surfaces.color(for: .secondaryText) ?? .secondary),
                           accent: rgb(override ?? surfaces.tint ?? .accentColor))
        }
        let theme = AppTheme(rawValue: appearance.theme) ?? .system
        // The Lock Screen can use a dark material even while the app is light.
        // Resolve System at the window, before item-specific theme overrides.
        let dark = theme == .dark || (theme == .system && systemDark)
        return Self(primary: variant(dark: dark), dark: nil)
    }
}
