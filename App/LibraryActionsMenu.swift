import SwiftUI

extension EnvironmentValues {
    @Entry var libraryActionsMenu: AnyView?
    #if os(macOS)
    @Entry var macLibrarySearchControl: AnyView?
    #endif
}
