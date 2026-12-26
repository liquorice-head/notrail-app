import CoreSpotlight
import NotesCore
import SwiftUI

@main
struct NotesPrototypeApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(LibrarySuggestions.visibilityPreference) private var showSuggestions = true
    #if os(iOS)
    @UIApplicationDelegateAdaptor(HomeScreenAppDelegate.self) private var appDelegate
    #elseif os(macOS)
    @NSApplicationDelegateAdaptor(MacLibraryLifecycle.self) private var appDelegate
    #endif
    private static let sharedLibrary = makeLibrary()
    @State private var library = Self.sharedLibrary
    private var accent: String { library.appearance.accent }
    private var theme: AppTheme { AppTheme(rawValue: library.appearance.theme) ?? .system }

    private var darkAppearance: AppAppearanceChoice {
        .resolve(library.appearance.darkAppearance, dark: true)
    }

    private var lightAppearance: AppAppearanceChoice {
        .resolve(library.appearance.lightAppearance, dark: false)
    }

    init() {
        #if os(iOS)
        MeetingRecordingSession.endAbandonedActivities()
        #endif
        let model = Self.sharedLibrary
        appDelegate.library = model
        model.publishCloudWidgets = { [weak model] in
            guard let model, TripWidgetsLifecycle.canPublish(model) else { return }
            TripWidgetsLifecycle.publishAfterDownload(model)
            await NoteChecklistWidgetLifecycle.publishAfterDownload(model)
            if #available(macOS 27.3, *) {
                await TicketActivities.shared.enqueue(.refresh, library: model).value
            }
        }
        if #available(macOS 27.3, *) {
            CompleteItem.handler = { session, revision, row in
                let library = Self.sharedLibrary
                await library.load()
                await NoteActivities.shared.enqueue(.complete(session: session, revision: revision, row: row),
                                                    library: library).value
                await NoteChecklistWidgetLifecycle.publishAfterDownload(library)
                await library.finishChecklistReminderNotificationChanges()
            }
        }
        // A CloudKit wake can launch the process without activating a window.
        model.startCloudSync()
    }

    private static func makeLibrary() -> LibraryModel {
        return LibraryModel(shareInbox: ShareInbox.shared(), allowsCloudSync: true, allowsChecklistNotifications: true)
    }

    private var libraryContent: some View {
        Group {
            LibraryView()
        }
        .environment(library)
        .environment(\.locale, AppLocalization.locale)
        .appTheme(theme, darkAppearance: darkAppearance, lightAppearance: lightAppearance,
                  accent: Palette.color(accent))
        .modifier(TicketActivityLifecycle(library: library))
        .modifier(TripWidgetsLifecycle(library: library))
        .modifier(NoteChecklistWidgetLifecycle(library: library))
        .onChange(of: showSuggestions, initial: true) { _, visible in
            library.suggestions.configure(enabled: visible, foreground: scenePhase == .active)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            library.suggestions.configure(enabled: showSuggestions, foreground: phase == .active)
            if phase == .active {
                library.reconcileChecklistReminderNotifications()
                library.refreshNoteActivities()
            }
            #if os(iOS)
            if phase == .active { LocalModels.shared.refreshDocuments() }
            library.automaticBackup.setActive(phase == .active)
            if phase == .background { library.finishChecklistReminderNotificationChangesInBackground() }
            #endif
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
                library.spotlightNote = UUID(uuidString: id)
            }
        }
    }

    private var window: some Scene {
        #if os(macOS)
        WindowGroup("Notrail", id: MacCallNotifications.libraryWindowID) { libraryContent }
            .commands {
                NoteKeyboardCommands()
                NotePasteCommands()
            }
        #else
        WindowGroup("Notrail") { libraryContent }
            .commands { NoteKeyboardCommands() }
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        window.defaultSize(width: 1120, height: 740)
        Settings {
            AppearanceSettings()
                .environment(library)
                .environment(\.locale, AppLocalization.locale)
                .appTheme(theme, darkAppearance: darkAppearance, lightAppearance: lightAppearance,
                          accent: Palette.color(accent))
                .frame(width: 470)
        }
        #else
        window
        #endif
    }
}
