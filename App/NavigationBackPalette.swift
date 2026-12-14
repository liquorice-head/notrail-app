#if os(iOS)
import SwiftUI
import UIKit

/// The preceding navigation item supplies UIKit's Back button for the current destination.
struct NavigationBackPalette: UIViewRepresentable {
    let color: Color?

    func makeUIView(context: Context) -> StyleView { StyleView() }

    func updateUIView(_ view: StyleView, context: Context) {
        view.update(color.map(UIColor.init))
    }

    static func dismantleUIView(_ view: StyleView, coordinator: ()) {
        view.restoreAppearance()
    }

    final class StyleView: UIView {
        private weak var navigationItem: UINavigationItem?
        private var styledButton: UIBarButtonItem?
        private var installedButton = false
        private var originalTint: UIColor?
        private var paletteTint: UIColor?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { restoreAppearance() }
            else { scheduleUpdate() }
        }

        func update(_ color: UIColor?) {
            paletteTint = color
            scheduleUpdate()
        }

        private func scheduleUpdate() {
            // SwiftUI can update this view before connecting its navigation controller.
            Task { @MainActor [weak self] in self?.applyAppearance() }
        }

        private func precedingItem() -> UINavigationItem? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UIViewController,
                   let navigation = controller as? UINavigationController ?? controller.navigationController,
                   let index = navigation.viewControllers.lastIndex(where: {
                       $0.viewIfLoaded.map { isDescendant(of: $0) } ?? false
                   }), index > 0 {
                    return navigation.viewControllers[index - 1].navigationItem
                }
                responder = current.next
            }
            return nil
        }

        private func applyAppearance() {
            guard window != nil, let color = paletteTint, let item = precedingItem() else {
                restoreAppearance()
                return
            }
            if item !== navigationItem || item.backBarButtonItem !== styledButton {
                restoreAppearance()
                navigationItem = item
                if let existing = item.backBarButtonItem {
                    styledButton = existing
                    originalTint = existing.tintColor
                } else {
                    let button = UIBarButtonItem(title: item.backButtonTitle ?? "", style: .plain, target: nil, action: nil)
                    item.backBarButtonItem = button
                    styledButton = button
                    installedButton = true
                }
            }
            if styledButton?.tintColor != color { styledButton?.tintColor = color }
        }

        func restoreAppearance() {
            if let item = navigationItem, let button = styledButton, item.backBarButtonItem === button {
                if installedButton { item.backBarButtonItem = nil }
                else { button.tintColor = originalTint }
            }
            navigationItem = nil
            styledButton = nil
            installedButton = false
            originalTint = nil
        }
    }
}
#endif
