#if os(macOS)
import AppKit
import SwiftUI

/// Anchors the native note menu to the trailing edge of its toolbar button.
struct MacNoteActionsButton<Content: View>: NSViewRepresentable {
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> MenuButton {
        let button = MenuButton()
        button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.setAccessibilityRole(.menuButton)
        button.setAccessibilityIdentifier("note-actions")
        button.target = button
        button.action = #selector(MenuButton.showMenu)
        return button
    }

    func updateNSView(_ button: MenuButton, context: Context) {
        let title = context.environment.locale.localized("Note Actions")
        button.toolTip = title
        button.setAccessibilityLabel(title)
        let root = content.environment(\.self, context.environment)
        button.makeMenu = { NSHostingMenu(rootView: root) }
    }

    final class MenuButton: NSButton, NSMenuDelegate {
        var makeMenu: (() -> NSMenu)?

        @objc func showMenu() {
            guard let window, let menu = makeMenu?() else { return }
            let anchor = window.convertToScreen(convert(bounds, to: nil))
            let limit = confinementRect(for: menu, on: window.screen)
            let x = max(limit.minX, min(anchor.maxX, limit.maxX) - menu.size.width)
            let point = NSPoint(x: x, y: anchor.minY - 3)
            menu.delegate = self
            menu.popUp(positioning: nil, at: point, in: nil)
        }

        func confinementRect(for menu: NSMenu, on screen: NSScreen?) -> NSRect {
            guard let window else { return .zero }
            return window.frame.intersection(screen?.visibleFrame ?? window.frame).insetBy(dx: 6, dy: 6)
        }
    }
}
#endif
