import SwiftUI

extension View {
    func navigationBackPalette(_ color: Color?) -> some View {
        #if os(iOS)
        background {
            NavigationBackPalette(color: color)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
import UIKit

/// Prepare the source item before UIKit starts animating the next screen.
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
            // UIKit detaches the source view during a push but still uses its Back item.
            if window != nil { scheduleUpdate() }
        }

        func update(_ color: UIColor?) {
            paletteTint = color
            scheduleUpdate()
        }

        private func scheduleUpdate() {
            // SwiftUI can update this view before connecting its navigation controller.
            Task { @MainActor [weak self] in self?.applyAppearance() }
        }

        private func sourceItem() -> UINavigationItem? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UIViewController,
                   let navigation = controller as? UINavigationController ?? controller.navigationController,
                   let index = navigation.viewControllers.lastIndex(where: {
                       $0.viewIfLoaded.map { isDescendant(of: $0) } ?? false
                   }) {
                    return navigation.viewControllers[index].navigationItem
                }
                responder = current.next
            }
            return nil
        }

        private func applyAppearance() {
            guard let color = paletteTint else {
                restoreAppearance()
                return
            }
            guard let item = window == nil ? navigationItem : sourceItem() else { return }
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
