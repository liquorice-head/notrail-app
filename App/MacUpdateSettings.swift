#if os(macOS)
import Sparkle
import SwiftUI

@MainActor
struct MacUpdateSettings: View {
    @State private var canCheckForUpdates = false

    var body: some View {
        Section("Updates") {
            Button("Check for Updates…") {
                MacLibraryLifecycle.updateController.checkForUpdates(nil)
            }
            .disabled(!canCheckForUpdates)
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text("Current version: \(version)")
                    .foregroundStyle(.secondary)
            }
        }
        .onReceive(MacLibraryLifecycle.updateController.updater.publisher(for: \.canCheckForUpdates)) {
            canCheckForUpdates = $0
        }
    }
}
#endif
