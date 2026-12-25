import Observation
import SwiftUI

enum LibrarySection: String, CaseIterable, Identifiable, Sendable {
    case beside, now
    case pinned, recent, folders, tags, archive, trash
    var id: Self { self }

    static func ordered(_ preference: String) -> [Self] {
        var result: [Self] = []
        for key in preference.split(separator: ",") {
            if let section = Self(rawValue: String(key)), !result.contains(section) { result.append(section) }
        }
        if !result.contains(.now) { result.insert(.now, at: 0) }
        if !result.contains(.beside) { result.insert(.beside, at: 0) }
        return result + allCases.filter { !result.contains($0) }
    }
}

/// Keep the source row in place during the gesture. Moving native List cells
/// before release can cancel their own input session.
@MainActor @Observable final class LibrarySectionReorder {
    private(set) var dragging: LibrarySection?
    private(set) var target: LibrarySection?
    private var initialSections: [LibrarySection] = []
    // During navigation a replacement cell can appear before its predecessor disappears.
    @ObservationIgnored private var frames: [UUID: (section: LibrarySection, bounds: CGRect)] = [:]

    var insertsBefore: Bool {
        guard let dragging, let target,
              let source = initialSections.firstIndex(of: dragging),
              let destination = initialSections.firstIndex(of: target) else { return false }
        return source > destination
    }

    func register(_ bounds: CGRect, for section: LibrarySection, rowID: UUID) {
        frames[rowID] = (section, bounds)
    }

    func unregister(rowID: UUID) { frames[rowID] = nil }

    func begin(_ section: LibrarySection, order: String) {
        dragging = section
        target = section
        initialSections = LibrarySection.ordered(order)
    }

    func update(at point: CGPoint) {
        target = frames.values.first { $0.bounds.insetBy(dx: 0, dy: -4).contains(point) }?.section
    }

    func finish() -> String? {
        defer { cancel() }
        guard let dragging, let target,
              let source = initialSections.firstIndex(of: dragging),
              let destination = initialSections.firstIndex(of: target) else { return nil }
        var result = initialSections
        result.move(fromOffsets: IndexSet(integer: source), toOffset: destination > source ? destination + 1 : destination)
        return result.map(\.rawValue).joined(separator: ",")
    }

    func cancel() {
        dragging = nil
        target = nil
        initialSections = []
    }
}

extension Animation {
    static let folderDisclosure = Animation.smooth(duration: 0.28, extraBounce: 0)
}

struct DisclosureChevron: View {
    let expanded: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .flipsForRightToLeftLayoutDirection(true)
    }
}

struct LibrarySectionHeader: View {
    let title: LocalizedStringKey
    let section: LibrarySection
    @Binding var expanded: Bool
    @Binding var order: String
    let reorder: LibrarySectionReorder
    var titleColor: Color? = nil
    var disclosureColor: Color? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .folderDisclosure) { expanded.toggle() }
        } label: {
            HStack {
                Text(title).foregroundStyle(titleColor ?? .primary)
                Spacer()
                DisclosureChevron(expanded: expanded)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(disclosureColor ?? .secondary)
            }
            .foregroundStyle(.primary)
            .textCase(nil)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .modifier(LibrarySectionDrag(section: section, order: $order, reorder: reorder))
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
}

struct LibrarySectionDrag: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var holding = false
    @State private var rowID = UUID()
    let section: LibrarySection
    @Binding var order: String
    let reorder: LibrarySectionReorder

    @ViewBuilder func body(content: Content) -> some View {
        let row = content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .accessibilityIdentifier("library-section-\(section.rawValue)")
            .background {
                GeometryReader { geometry in
                    let bounds = geometry.frame(in: .global)
                    Color.clear
                        .onAppear { reorder.register(bounds, for: section, rowID: rowID) }
                        .onChange(of: bounds) { _, bounds in reorder.register(bounds, for: section, rowID: rowID) }
                        .onDisappear { reorder.unregister(rowID: rowID) }
                }
                .allowsHitTesting(false)
            }
            .opacity(reorder.dragging == section ? 0.6 : 1)
            .overlay(alignment: reorder.insertsBefore ? .top : .bottom) {
                if reorder.target == section && reorder.dragging != nil && reorder.dragging != section {
                    Rectangle().fill(.tint).frame(height: 2).allowsHitTesting(false)
                }
            }
            .onChange(of: holding) { _, value in
                if !value {
                    Task { @MainActor in
                        await Task.yield()
                        if reorder.dragging == section { reorder.cancel() }
                    }
                }
            }
        #if os(macOS)
        row.simultaneousGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .global)
                .updating($holding) { _, holding, _ in holding = true }
                .onChanged { update($0.location) }
                .onEnded { _ in finish() })
        #else
        row.gesture(LibrarySectionHoldGesture(onChange: update, onEnd: finish,
                                              onCancel: { if reorder.dragging == section { reorder.cancel() } }))
        #endif
    }

    private func update(_ point: CGPoint) {
        if reorder.dragging != section { reorder.begin(section, order: order) }
        let previous = reorder.target
        reorder.update(at: point)
        if let target = reorder.target, target != section, target != previous { AppHaptics.play(.selection) }
    }

    private func finish() {
        guard reorder.dragging == section, let result = reorder.finish() else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { order = result }
    }
}


#if os(iOS)
import UIKit

private struct LibrarySectionHoldGesture: UIGestureRecognizerRepresentable {
    let onChange: (CGPoint) -> Void
    let onEnd: () -> Void
    let onCancel: () -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            !(otherGestureRecognizer is UIPanGestureRecognizer)
        }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.minimumPressDuration = 0.45
        recognizer.allowableMovement = 16
        recognizer.cancelsTouchesInView = true
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        // Callbacks are read from the current representable in handleUIGestureRecognizerAction.
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: onChange(context.converter.location(in: .global))
        case .ended: onEnd()
        case .cancelled, .failed: onCancel()
        default: break
        }
    }
}
#endif
