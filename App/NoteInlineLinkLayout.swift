import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Adds display space after a paragraph while leaving its characters and selection ranges intact.
@MainActor final class NoteInlineLinkLayout: NSObject, @preconcurrency NSLayoutManagerDelegate {
    #if os(macOS)
    typealias NativeTextView = NSTextView
    typealias NativeView = NSView
    #else
    typealias NativeTextView = UITextView
    typealias NativeView = UIView
    #endif
    private typealias Anchor = NoteLinkPresentation.Anchor

    @MainActor private final class Panel {
        let id: UUID
        var height: CGFloat = 36
        #if os(macOS)
        let view: NSHostingView<AnyView>
        init(id: UUID, content: AnyView) {
            self.id = id
            view = NSHostingView(rootView: content)
            view.sizingOptions = []
        }
        func attach(to textView: NSTextView) { textView.addSubview(view) }
        func remove() { view.removeFromSuperview() }
        #else
        let controller: UIHostingController<AnyView>
        var view: UIView { controller.view }
        init(id: UUID, content: AnyView) {
            self.id = id
            controller = UIHostingController(rootView: content)
            view.backgroundColor = .clear
        }
        func attach(to textView: UITextView) {
            let parent = sequence(first: textView.next, next: { $0?.next })
                .compactMap { $0 as? UIViewController }.first
            parent?.addChild(controller)
            textView.addSubview(view)
            if let parent { controller.didMove(toParent: parent) }
        }
        func remove() {
            controller.willMove(toParent: nil)
            view.removeFromSuperview()
            controller.removeFromParent()
        }
        #endif
    }

    private let spacing: CGFloat = 6
    private var anchors: [Anchor] = []
    private var panels: [Anchor.Key: Panel] = [:]
    private var reservations: [Int: CGFloat] = [:]
    private var useSharedCache = true
    private var bodyTitleRange: NSRange?
    private var bodyTitleGap: CGFloat = 0

    var views: [NativeView] { anchors.compactMap { panels[$0.key]?.view } }

    func isExpanded(_ anchor: NoteLinkPresentation.Anchor) -> Bool { panels[anchor.key] != nil }

    func install(_ anchors: [NoteLinkPresentation.Anchor], in view: NativeTextView,
                 useSharedCache: Bool, bodyTitleRange: NSRange?, bodyTitleGap: CGFloat) {
        let valid = Set(anchors.map(\.key))
        let removed = panels.keys.filter { self.useSharedCache != useSharedCache || !valid.contains($0) }
        let hadPanels = !panels.isEmpty
        for key in removed { panels.removeValue(forKey: key)?.remove() }
        self.anchors = anchors
        self.useSharedCache = useSharedCache
        self.bodyTitleRange = bodyTitleRange
        self.bodyTitleGap = bodyTitleGap
        if hadPanels { invalidateLayout(in: view) }
    }

    func toggle(_ anchor: NoteLinkPresentation.Anchor, in view: NativeTextView) {
        if let panel = panels.removeValue(forKey: anchor.key) {
            panel.remove()
        } else {
            let key = anchor.key
            let id = UUID()
            let content = NoteLinkDetails(url: key.url, useSharedCache: useSharedCache)
                .environment(\.locale, AppLocalization.locale)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { [weak self, weak view] height in
                    // The hosting view can measure while TextKit is still in layout.
                    DispatchQueue.main.async { [weak self, weak view] in
                        guard let self, let view, let panel = self.panels[key], panel.id == id,
                              height > 0, panel.height != height else { return }
                        panel.height = height
                        self.invalidateLayout(in: view)
                    }
                }
            let panel = Panel(id: id, content: AnyView(content))
            panels[key] = panel
            panel.attach(to: view)
        }
        invalidateLayout(in: view)
    }

    func layout(in view: NativeTextView) {
        for (panel, frame) in frames(in: view) where panel.view.frame != frame {
            panel.view.frame = frame
        }
    }

    func bottom(in view: NativeTextView) -> CGFloat? {
        frames(in: view).map { $0.1.maxY }.max()
    }

    func layoutManager(_ layoutManager: NSLayoutManager, paragraphSpacingAfterGlyphAt glyphIndex: Int,
                       withProposedLineFragmentRect rect: CGRect) -> CGFloat {
        guard let storage = layoutManager.textStorage, storage.length > 0 else { return 0 }
        let character = min(storage.length - 1, layoutManager.characterIndexForGlyph(at: glyphIndex))
        let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: character, length: 0))
        let style = storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
        return (style?.paragraphSpacing ?? 0) + (reservations[paragraph.location] ?? 0)
    }

    private func invalidateLayout(in view: NativeTextView) {
        reservations.removeAll(keepingCapacity: true)
        for anchor in anchors {
            if let panel = panels[anchor.key] {
                reservations[anchor.paragraph.location, default: 0] += spacing + panel.height
            }
        }
        #if os(macOS)
        guard let layout = view.layoutManager else { return }
        #else
        let layout = view.layoutManager
        #endif
        layout.delegate = reservations.isEmpty ? nil : self
        if let storage = layout.textStorage, storage.length > 0 {
            layout.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
        }
        view.invalidateIntrinsicContentSize()
        #if os(macOS)
        view.needsLayout = true
        #else
        view.setNeedsLayout()
        #endif
    }

    private func frames(in view: NativeTextView) -> [(Panel, CGRect)] {
        guard !panels.isEmpty else { return [] }
        #if os(macOS)
        guard let layout = view.layoutManager, let container = view.textContainer else { return [] }
        let origin = view.textContainerOrigin
        let containerWidth = container.containerSize.width
        #else
        let layout = view.layoutManager, container = view.textContainer
        let origin = CGPoint(x: view.textContainerInset.left, y: view.textContainerInset.top)
        let containerWidth = container.size.width
        #endif
        guard let storage = layout.textStorage, storage.length > 0 else { return [] }
        let width = min(460, max(1, containerWidth - 2 * container.lineFragmentPadding))
        let text = storage.string as NSString
        var bottoms: [Int: CGFloat] = [:]
        return anchors.compactMap { anchor in
            guard let panel = panels[anchor.key], NSMaxRange(anchor.paragraph) <= storage.length else { return nil }
            let start = anchor.paragraph.location
            var bottom: CGFloat
            if let previous = bottoms[start] {
                bottom = previous
            } else {
                var contentsEnd = 0
                text.getParagraphStart(nil, end: nil, contentsEnd: &contentsEnd, for: anchor.slot)
                let lastCharacter = max(start, contentsEnd - 1)
                let glyph = layout.glyphIndexForCharacter(at: lastCharacter)
                let line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                bottom = origin.y + line.maxY
                if let title = bodyTitleRange, NSLocationInRange(NSMaxRange(title) - 1, anchor.paragraph) {
                    bottom += bodyTitleGap
                }
            }
            let frame = CGRect(x: origin.x + container.lineFragmentPadding,
                               y: bottom + spacing, width: width, height: panel.height)
            bottoms[start] = frame.maxY
            return (panel, frame)
        }
    }
}
