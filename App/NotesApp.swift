import CoreSpotlight
import NotesCore
import SwiftUI

@main
struct NotesPrototypeApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(HomeScreenAppDelegate.self) private var appDelegate
    #elseif os(macOS)
    @NSApplicationDelegateAdaptor(MacLibraryLifecycle.self) private var appDelegate
    #endif
    private static let sharedLibrary = makeLibrary()
    @State private var library = Self.sharedLibrary
    private var accent: String { library.appearance.accent }
    private var theme: AppTheme { AppTheme(rawValue: library.appearance.theme) ?? .system }

    init() {
        #if os(macOS)
        appDelegate.library = Self.sharedLibrary
        #endif
        // A CloudKit wake can launch the process without activating a window.
        Self.sharedLibrary.startCloudSync()
    }

    private static func makeLibrary() -> LibraryModel {
        return LibraryModel(shareInbox: ShareInbox.shared(), allowsCloudSync: true)
    }

    private var window: some Scene {
        WindowGroup("Notrail") {
            Group {
                LibraryView()
            }
                .environment(library)
                .environment(\.locale, AppLocalization.locale)
                .appTheme(theme)
                .tint(Palette.color(accent))
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    if let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
                        library.spotlightNote = UUID(uuidString: id)
                    }
                }
        }
        .commands {
            NoteKeyboardCommands()
            #if os(macOS)
            NotePasteCommands()
            #endif
        }
    }

    var body: some Scene {
        #if os(macOS)
        window.defaultSize(width: 1120, height: 740)
        Settings {
            AppearanceSettings()
                .environment(library)
                .environment(\.locale, AppLocalization.locale)
                .appTheme(theme)
                .tint(Palette.color(accent))
                .frame(width: 470)
        }
        #else
        window
        #endif
    }
}
