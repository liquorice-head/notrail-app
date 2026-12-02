import SwiftUI
import UniformTypeIdentifiers

enum NotePasteAttachment: Sendable {
    case file(URL)
    case image(Data, UTType)

    #if os(macOS)
    @MainActor
    static func read(_ pasteboard: NSPasteboard) -> [Self] {
        (pasteboard.pasteboardItems ?? []).compactMap { item in
            // A Finder item may carry both a file URL and an image preview. Keep the original file.
            if let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL {
                return .file(url)
            }
            for pasteboardType in item.types {
                guard let type = UTType(pasteboardType.rawValue), type.conforms(to: .image),
                      let data = item.data(forType: pasteboardType), !data.isEmpty else { continue }
                return .image(data, type)
            }
            return nil
        }
    }
    #else
    @MainActor
    static func read(_ provider: NSItemProvider) async -> Self? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = await withCheckedContinuation({ continuation in
               _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
           }), url.isFileURL {
            return .file(url)
        }
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = UTType(identifier), type.conforms(to: .image) else { continue }
            let data = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data, !data.isEmpty { return .image(data, type) }
        }
        return nil
    }
    #endif
}

#if os(macOS)
// The rich text view consumes native Paste before SwiftUI's paste destination can see it.
// Route the menu command through the note in the key window, then let AppKit handle text.
struct NotePasteTarget: NSViewRepresentable {
    let perform: @MainActor () -> Bool

    final class Target: NSView {
        var perform: (@MainActor () -> Bool)?
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.perform = perform }

    static func pasteInKeyWindow() -> Bool {
        guard let window = NSApp.keyWindow, window.firstResponder is NSTextView,
              let content = window.contentView else { return false }
        return paste(in: content)
    }

    private static func paste(in view: NSView) -> Bool {
        if let target = view as? Target { return target.perform?() ?? false }
        return view.subviews.contains { paste(in: $0) }
    }
}

struct NotePasteCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .pasteboard) {
            editCommand("Cut", action: #selector(NSText.cut(_:))).keyboardShortcut("x")
            editCommand("Copy", action: #selector(NSText.copy(_:))).keyboardShortcut("c")
            Button(AppLocalization.paste) {
                if let editor = NSApp.keyWindow?.firstResponder as? MacNoteTextEditor.TextView {
                    editor.paste(nil)
                } else if let editor = NSApp.keyWindow?.firstResponder as? MacMarkdownTextEditor.TextView {
                    editor.paste(nil)
                } else if !NotePasteTarget.pasteInKeyWindow() { send(#selector(NSText.paste(_:))) }
            }
            .keyboardShortcut("v")
            editCommand("Delete", action: #selector(NSText.delete(_:)))
            editCommand("Select All Text", action: #selector(NSText.selectAll(_:))).keyboardShortcut("a")
        }
    }

    private func editCommand(_ title: LocalizedStringKey, action: Selector) -> some View {
        Button(title) { send(action) }
    }

    private func send(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }
}
#endif
