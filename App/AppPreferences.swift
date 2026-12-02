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

extension View {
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
