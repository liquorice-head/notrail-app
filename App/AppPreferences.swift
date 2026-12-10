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

enum DarkAppearance: String, CaseIterable, Identifiable {
    case black, gray, dracula, solarized, material, nord

    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .black: "Black"
        case .gray: "Gray"
        case .dracula: "Dracula"
        case .solarized: "Solarized Dark"
        case .material: "Material 3 Dark"
        case .nord: "Nord"
        }
    }

    var palette: AppSurfacePalette {
        switch self {
        case .black: .system
        case .gray: .darkGray
        case .dracula: .dracula
        case .solarized: .solarizedDark
        case .material: .materialDark
        case .nord: .nord
        }
    }

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .black
    }
}

enum LightAppearance: String, CaseIterable, Identifiable {
    case standard, solarized, material

    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .standard: "Default"
        case .solarized: "Solarized Light"
        case .material: "Material 3 Light"
        }
    }

    var palette: AppSurfacePalette {
        switch self {
        case .standard: .system
        case .solarized: .solarizedLight
        case .material: .materialLight
        }
    }

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .standard
    }
}

enum AppSurfacePalette {
    case system, darkGray, dracula, solarizedLight, solarizedDark, materialLight, materialDark, nord

    private struct Colors {
        let workspace: UInt32
        let elevated: UInt32
        let accent: UInt32?
    }

    private var colors: Colors? {
        switch self {
        case .system: nil
        case .darkGray: Colors(workspace: 0x262628, elevated: 0x303032, accent: nil)
        case .dracula: Colors(workspace: 0x282A36, elevated: 0x383A4C, accent: 0xBD93F9)
        case .solarizedLight: Colors(workspace: 0xFDF6E3, elevated: 0xEEE8D5, accent: 0x146999)
        case .solarizedDark: Colors(workspace: 0x002B36, elevated: 0x073642, accent: 0x66B9EB)
        case .materialLight: Colors(workspace: 0xFFFBFE, elevated: 0xF3EDF7, accent: 0x6750A4)
        case .materialDark: Colors(workspace: 0x1C1B1F, elevated: 0x2B2930, accent: 0xD0BCFF)
        case .nord: Colors(workspace: 0x2E3440, elevated: 0x3B4252, accent: 0x88C0D0)
        }
    }

    var isCustom: Bool { self != .system }
    var tint: Color? { colors?.accent.map(Self.color) }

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
    @Entry var appSurfacePalette: AppSurfacePalette = .system
}

private struct AppSurfaceTheme: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let theme: AppTheme
    let darkAppearance: DarkAppearance
    let lightAppearance: LightAppearance
    let accent: Color?

    func body(content: Content) -> some View {
        // Resolve the window theme before personalized backgrounds adjust contrast locally.
        let dark = theme == .dark || (theme == .system && colorScheme == .dark)
        let surfaces = dark ? darkAppearance.palette : lightAppearance.palette
        return content
            .environment(\.appSurfacePalette, surfaces)
            .tint(accent ?? surfaces.tint)
            .accentColor(accent ?? surfaces.tint)
    }
}

extension View {
    func appTheme(_ theme: AppTheme, darkAppearance: DarkAppearance,
                  lightAppearance: LightAppearance, accent: Color?) -> some View {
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
