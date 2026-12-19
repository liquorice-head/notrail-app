import Foundation

enum AppIconFamily: String, CaseIterable, Identifiable {
    case original, paper, dracula, ink

    var id: String { rawValue }

    func previewName(isDark: Bool) -> String {
        #if os(macOS)
        let prefix = "Dock"
        #else
        let prefix = "Preview"
        #endif
        return prefix + rawValue.capitalized + (isDark ? "Dark" : "Light")
    }

    #if os(macOS)
    static let dockPreference = "preferredIconFamily"
    #endif
}
