#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Attaches native interactions to the reusable List row without intercepting taps or swipes.
struct IOSLibraryRowTransfer: UIViewRepresentable {
    let source: LibraryDragItem?
    let destination: LibraryRowDestination?

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) {
        view.source = source
        view.destination = destination
        view.attach()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: UIView, UIDragInteractionDelegate, UIDropInteractionDelegate {
        var source: LibraryDragItem?
        var destination: LibraryRowDestination?
        private lazy var drag = UIDragInteraction(delegate: self)
        private lazy var drop = UIDropInteraction(delegate: self)

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            layer.cornerRadius = AppLayout.cornerRadius
            layer.cornerCurve = .continuous
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attach()
        }

        func attach() {
            var ancestor = superview
            while ancestor != nil && !(ancestor is UICollectionReusableView) { ancestor = ancestor?.superview }
            guard window != nil, let ancestor else {
                detach()
                return
            }
            let host = (ancestor as? UICollectionViewCell)?.contentView ?? ancestor
            drag.isEnabled = true
            attach(drag, to: source == nil ? nil : host)
            attach(drop, to: destination == nil ? nil : host)
        }

        private func attach(_ interaction: UIInteraction, to host: UIView?) {
            guard interaction.view !== host else { return }
            interaction.view?.removeInteraction(interaction)
            host?.addInteraction(interaction)
        }

        func detach() {
            backgroundColor = .clear
            drag.view?.removeInteraction(drag)
            drop.view?.removeInteraction(drop)
        }

        func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
            guard let source else { return [] }
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: UTType.notrailLibraryMove.identifier, visibility: .ownProcess) { completion in
                do { completion(try JSONEncoder().encode(source), nil) }
                catch { completion(nil, error) }
                return nil
            }
            let item = UIDragItem(itemProvider: provider)
            item.localObject = source
            return [item]
        }

        func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
            true
        }

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
            guard let destination, let items = localItems(in: session) else { return false }
            return destination.accepts(items)
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: UIDropSession) {
            backgroundColor = UIColor(Color.accentColor).withAlphaComponent(0.18)
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
            UIDropProposal(operation: dropInteraction(interaction, canHandle: session) ? .move : .forbidden)
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
            backgroundColor = .clear
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
            backgroundColor = .clear
        }

        func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
            backgroundColor = .clear
            if let items = localItems(in: session) { destination?.perform(items) }
        }

        private func localItems(in session: UIDropSession) -> [LibraryDragItem]? {
            guard session.localDragSession != nil else { return nil }
            let items = session.items.compactMap { $0.localObject as? LibraryDragItem }
            return items.count == session.items.count ? items : nil
        }
    }
}
#endif
