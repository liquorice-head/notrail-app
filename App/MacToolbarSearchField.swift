#if os(macOS)
import AppKit
import SwiftUI

struct MacToolbarSearchField: NSViewRepresentable {
    @Binding var query: String
    @Binding var focusRequested: Bool
    let prompt: String
    let onFocus: (Bool) -> Void
    let onCancel: () -> Void

    final class Field: NSTextField {
        var focusWhenReady: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { focusWhenReady?() }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: MacToolbarSearchField

        init(_ parent: MacToolbarSearchField) { self.parent = parent }

        @MainActor func focusIfRequested(_ field: Field) {
            guard parent.focusRequested, field.window != nil else { return }
            // A SwiftUI toolbar item can be updated before its AppKit field joins the key window.
            Task { @MainActor [weak self, weak field] in
                guard let self, let field, parent.focusRequested,
                      let window = field.window, window.makeFirstResponder(field) else { return }
                parent.focusRequested = false
                parent.onFocus(true)
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.query = field.stringValue
        }

        func controlTextDidBeginEditing(_ notification: Notification) { parent.onFocus(true) }
        func controlTextDidEndEditing(_ notification: Notification) { parent.onFocus(false) }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)), !textView.hasMarkedText() else { return false }
            parent.onCancel()
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.setAccessibilityIdentifier("library-search")
        field.setAccessibilitySubrole(.searchField)
        field.delegate = context.coordinator
        field.focusWhenReady = { [weak field, weak coordinator = context.coordinator] in
            if let field { coordinator?.focusIfRequested(field) }
        }
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        if field.stringValue != query { field.stringValue = query }
        context.coordinator.focusIfRequested(field)
    }
}
#endif
