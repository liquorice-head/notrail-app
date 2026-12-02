import Foundation

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor enum AppHaptics {
    enum Feedback {
        case selection, lightImpact, mediumImpact, success, error
    }

    static let preference = "haptics"

    #if os(iOS)
    private static let selection = UISelectionFeedbackGenerator()
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let notification = UINotificationFeedbackGenerator()
    #endif

    static func play(_ feedback: Feedback) {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: preference) == nil || defaults.bool(forKey: preference) else { return }
        #if os(iOS)
        switch feedback {
        case .selection: selection.selectionChanged()
        case .lightImpact: lightImpact.impactOccurred()
        case .mediumImpact: mediumImpact.impactOccurred()
        case .success: notification.notificationOccurred(.success)
        case .error: notification.notificationOccurred(.error)
        }
        #elseif os(macOS)
        let pattern: NSHapticFeedbackManager.FeedbackPattern = feedback == .selection ? .levelChange : .generic
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        #endif
    }
}
