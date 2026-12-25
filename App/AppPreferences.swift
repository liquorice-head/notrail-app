import NotesCore
import SwiftUI

enum AppLocalization {
    static var locale: Locale {
        let region = Locale.autoupdatingCurrent.region
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        return Locale(languageCode: Locale.LanguageCode(language), languageRegion: region)
    }

    // History and retrying a voice operation share a Russian label but have
    // different English terms. Keep their localization keys independent.
    static var redo: String {
        text(LocalizedStringResource("note-history-redo", defaultValue: "Redo"))
    }

    static var paste: String {
        text(LocalizedStringResource("note-clipboard-paste", defaultValue: "Paste"))
    }

    static func text(_ resource: LocalizedStringResource) -> String {
        locale.localized(resource)
    }

    static func message(for error: any Error) -> String {
        Bundle.main.localizedString(forKey: error.localizedDescription, value: nil, table: nil,
                                    localizations: [locale.language])
    }
}

extension Locale {
    func localized(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = self
        return String(localized: resource)
    }
}

extension Note {
    func displayTitle(in locale: Locale) -> String {
        displayTitle(untitled: locale.localized("Untitled"), locked: locale.localized("Locked Note"))
    }

    func preview(in locale: Locale) -> String {
        preview(locked: locale.localized("Open to unlock"),
                voiceDraft: locale.localized("Voice Draft"))
    }
}

enum VoiceDraftTitle {
    private static let title: LocalizedStringResource = "Voice Draft"

    static var localized: String { AppLocalization.text(title) }

    static func matches(_ value: String) -> Bool {
        // A draft can be recorded in one interface language and formatted in another.
        Bundle.main.localizations.contains { Locale(identifier: $0).localized(title) == value }
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark

    static let preference = "appTheme"
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    #if os(iOS)
    fileprivate var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
    #elseif os(macOS)
    fileprivate var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
    #endif
}

@MainActor
struct AppAppearanceChoice: Identifiable {
    let id: String
    let title: LocalizedStringKey
    let palette: AppSurfacePalette

    static let dark = [
        Self(id: "black", title: "Black", palette: .system),
        Self(id: "gray", title: "Gray", palette: .darkGray),
    ] + named(dark: true) + [
        Self(id: "solarized", title: "Solarized Dark", palette: .solarizedDark),
        Self(id: "material", title: "Material 3 Dark", palette: .materialDark),
    ]

    static let light = [
        Self(id: "standard", title: "Default", palette: .system),
    ] + named(dark: false) + [
        Self(id: "solarized", title: "Solarized Light", palette: .solarizedLight),
        Self(id: "material", title: "Material 3 Light", palette: .materialLight),
    ]

    static func resolve(_ id: String?, dark: Bool) -> Self {
        let choices = dark ? Self.dark : Self.light
        return choices.first { $0.id == id } ?? choices[0]
    }

    private static func named(dark: Bool) -> [Self] {
        AppThemePalette.all.filter { $0.isDark == dark }.map {
            Self(id: $0.id, title: LocalizedStringKey($0.name), palette: .named($0))
        }
    }
}

enum AppSurfacePalette: Equatable {
    case system, darkGray, solarizedLight, solarizedDark, materialLight, materialDark
    case named(AppThemePalette, contrastBackdrop: UInt32? = nil)

    private struct Colors {
        let workspace: UInt32
        let elevated: UInt32
        let accent: UInt32?
    }

    private var colors: Colors? {
        switch self {
        case .system: nil
        case .darkGray: Colors(workspace: 0x262628, elevated: 0x303032, accent: nil)
        case .solarizedLight: Colors(workspace: 0xFDF6E3, elevated: 0xEEE8D5, accent: 0x146999)
        case .solarizedDark: Colors(workspace: 0x002B36, elevated: 0x073642, accent: 0x66B9EB)
        case .materialLight: Colors(workspace: 0xFFFBFE, elevated: 0xF3EDF7, accent: 0x6750A4)
        case .materialDark: Colors(workspace: 0x1C1B1F, elevated: 0x2B2930, accent: 0xD0BCFF)
        case .named(let palette, _):
            Colors(workspace: palette.background, elevated: palette.surface, accent: palette.color(for: .action))
        }
    }

    func color(for role: AppThemePalette.Role) -> Color? {
        guard case .named(let palette, let contrastBackdrop) = self else { return nil }
        return palette.color(for: role, on: contrastBackdrop).map(Self.color)
    }

    func forBackground(_ background: LibraryBackground?) -> Self {
        guard case .named(let palette, _) = self, let rgb = background?.backdropRGB else { return self }
        return .named(palette, contrastBackdrop: rgb)
    }

    func editingAccent(_ override: Color?, on background: LibraryBackground?, dark: Bool) -> Color? {
        guard let rgb = background?.backdropRGB, let scheme = background?.contentColorScheme else {
            return windowAccent(override, dark: dark)
        }
        return resolvedAccent(override ?? tint, on: rgb, scheme: scheme)
    }

    func windowAccent(_ override: Color?, dark: Bool) -> Color? {
        guard let override else { return tint }
        let base = colors?.workspace ?? (dark ? 0 : 0xFFFFFF)
        return resolvedAccent(override, on: base, scheme: dark ? .dark : .light)
    }

    private func resolvedAccent(_ accent: Color?, on rgb: UInt32, scheme: ColorScheme) -> Color? {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let resolved = (accent ?? .accentColor).resolve(in: environment)
        func byte(_ component: Float) -> UInt32 { UInt32((min(1, max(0, component)) * 255).rounded()) }
        let value = byte(resolved.red) << 16 | byte(resolved.green) << 8 | byte(resolved.blue)
        let readable = AppThemePalette.editingAccent(value, on: rgb)
        return readable == value ? accent : Self.color(readable)
    }

    var contrastingMonochrome: Color? {
        guard case .named(_, let background?) = self else { return nil }
        return Self.color(AppThemePalette.contrastingMonochrome(on: background))
    }

    var hasSemanticColors: Bool {
        if case .named = self { return true }
        return false
    }

    var isCustom: Bool { self != .system }
    var tint: Color? { colors?.accent.map(Self.color) }

    func designPanel(on background: LibraryBackground?) -> Color {
        // Custom canvases set their own text and caret contrast independently of the window.
        if background?.backdropRGB != nil { return .primary.opacity(0.055) }
        return colors.map { Self.color($0.elevated) } ?? .primary.opacity(0.06)
    }

    var workspace: Color {
        if let colors { return Self.color(colors.workspace) }
        #if os(macOS)
        return Color(nsColor: .windowBackgroundColor)
        #else
        return Color(uiColor: .systemBackground)
        #endif
    }

    #if os(iOS)
    var groupedRow: Color {
        colors.map { Self.color($0.elevated) } ?? Color(uiColor: .secondarySystemGroupedBackground)
    }

    var elevated: Color {
        colors.map { Self.color($0.elevated) } ?? Color(uiColor: .secondarySystemBackground)
    }
    #endif

    private static func color(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }
}

extension EnvironmentValues {
    @Entry var personalizedCanvas: LibraryBackground? = nil
    @Entry var usesNewDesign: Bool = true
    @Entry var noteInsertionColor: Color? = nil
    @Entry var appSurfacePalette: AppSurfacePalette = .system
}

private struct AppSurfaceTheme: ViewModifier {
    @AppStorage("usesNewDesign") private var usesNewDesign = true
    @Environment(\.colorScheme) private var colorScheme
    let theme: AppTheme
    let darkAppearance: AppAppearanceChoice
    let lightAppearance: AppAppearanceChoice
    let accent: Color?

    func body(content: Content) -> some View {
        // Resolve the window theme before personalized backgrounds adjust contrast locally.
        let dark = theme == .dark || (theme == .system && colorScheme == .dark)
        let surfaces = dark ? darkAppearance.palette : lightAppearance.palette
        let visibleAccent = surfaces.windowAccent(accent, dark: dark)
        return content
            .environment(\.usesNewDesign, usesNewDesign)
            .environment(\.appSurfacePalette, surfaces)
            .tint(visibleAccent)
            .accentColor(visibleAccent)
    }
}

extension View {
    func appTheme(_ theme: AppTheme, darkAppearance: AppAppearanceChoice,
                  lightAppearance: AppAppearanceChoice, accent: Color?) -> some View {
        modifier(AppSurfaceTheme(theme: theme, darkAppearance: darkAppearance,
                                 lightAppearance: lightAppearance, accent: accent))
            .appTheme(theme)
    }

    func appTheme(_ theme: AppTheme) -> some View {
        #if os(iOS)
        background {
            WindowTheme(style: theme.interfaceStyle)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        #elseif os(macOS)
        onChange(of: theme, initial: true) { _, theme in
            NSApplication.shared.appearance = theme.appearance
        }
        #endif
    }
}

#if os(iOS)
// Set the window style so sheets and menus follow the theme even while open.
private struct WindowTheme: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> StyleView { StyleView() }
    func updateUIView(_ view: StyleView, context: Context) { view.style = style }

    final class StyleView: UIView {
        var style: UIUserInterfaceStyle = .unspecified {
            didSet { applyStyle() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            applyStyle()
        }

        private func applyStyle() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            window.overrideUserInterfaceStyle = style
        }
    }
}
#endif
