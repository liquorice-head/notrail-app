#if os(iOS)
import Combine
import UIKit
import SwiftUI

final class HomeScreenAppDelegate: NSObject, UIApplicationDelegate {
    var library: LibraryModel?

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        LocalModels.shared.backgroundEvents(identifier: identifier, completion: completionHandler)
    }

    func application(
        _ application: UIApplication,
        willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        LocalModels.shared.restoreDownloads()
        if let library {
            TicketActivities.shared.registerBackgroundTask(library: library)
            library.automaticBackup.registerBackgroundTask()
            library.automaticBackup.start(library: library)
            library.startChecklistReminderNotifications()
        }
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication {
            configuration.delegateClass = HomeScreenSceneDelegate.self
        }
        return configuration
    }
}

final class HomeScreenSceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    @Published var pendingAction: HomeScreenAction?

    func presentTicketOverSheet(_ document: TripDocumentReference) -> Bool {
        let scene = UIApplication.shared.connectedScenes.first { $0.delegate === self } as? UIWindowScene
        guard var presenter = scene?.keyWindow?.rootViewController?.presentedViewController else { return false }
        while let child = presenter.presentedViewController { presenter = child }
        guard !presenter.isBeingDismissed else { return false }
        let sheet = TripDocumentSheet(document: document).environment(\.locale, AppLocalization.locale)
        presenter.present(UIHostingController(rootView: sheet), animated: true)
        return true
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem { pendingAction = HomeScreenAction(item) }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        guard let action = HomeScreenAction(item) else { return false }
        pendingAction = action
        return true
    }
}

enum HomeScreenAction: Equatable {
    case newNote, voiceNote, recentNote(UUID)

    fileprivate static let recentType = "com.liquorice.notesprototype.recent-note"
    fileprivate static let noteIDKey = "noteID"

    init?(_ item: UIApplicationShortcutItem) {
        switch item.type {
        case "com.liquorice.notesprototype.new-note": self = .newNote
        case "com.liquorice.notesprototype.voice-note": self = .voiceNote
        case Self.recentType:
            guard let value = item.userInfo?[Self.noteIDKey] as? String,
                  let id = UUID(uuidString: value) else { return nil }
            self = .recentNote(id)
        default: return nil
        }
    }
}

struct HomeScreenRecentNote: Equatable {
    let id: UUID
    let title: String

    var shortcutItem: UIApplicationShortcutItem {
        UIApplicationShortcutItem(
            type: HomeScreenAction.recentType,
            localizedTitle: title,
            localizedSubtitle: nil,
            icon: UIApplicationShortcutIcon(systemImageName: "note.text"),
            userInfo: [HomeScreenAction.noteIDKey: id.uuidString as NSString]
        )
    }
}
#endif
