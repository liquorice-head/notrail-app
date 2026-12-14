#if os(iOS)
import SwiftUI

@Observable @MainActor
final class LibrarySwipeGroup {
    var active: UUID?
}

enum LibrarySwipeFrame {
    case grouped
    case sidebar
    case column(first: Bool, last: Bool)
    case iPadNote
}

extension EnvironmentValues {
    @Entry var librarySwipeFrame: LibrarySwipeFrame = .grouped
    @Entry var librarySwipesEnabled = true
}

struct LibrarySwipeAction {
    let title: LocalizedStringKey
    let icon: String
    let identifier: String
    let feedback: AppHaptics.Feedback
    let perform: () -> Bool
}

/// The color occupies the space uncovered by the rounded moving row. Cutting its
/// silhouette out of the fill keeps native selection and personalized backgrounds visible.
private struct SwipeUnderlay: View {
    let offset: CGFloat
    let radius: CGFloat
    let color: Color

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let band = min(abs(offset) + radius, size.width)
            let exposed = CGRect(x: offset > 0 ? 0 : size.width - band, y: 0, width: band, height: size.height)
            context.clip(to: Path(exposed))
            var fill = Path(bounds)
            fill.addPath(RoundedRectangle(cornerRadius: radius).path(in: bounds.offsetBy(dx: offset, dy: 0)))
            context.fill(fill, with: .color(color), style: FillStyle(eoFill: true))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LibrarySwipeCard: ViewModifier {
    @Environment(\.appSurfacePalette) private var surfaces
    @Environment(LibrarySwipeGroup.self) private var group
    @Environment(\.librarySwipeFrame) private var frame
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    let pin: LibrarySwipeAction?
    let trash: LibrarySwipeAction
    let isFolder: Bool

    @State private var instance = UUID()
    @State private var offset: CGFloat = 0
    @State private var start: CGFloat = 0
    @State private var width: CGFloat = 0
    @State private var signaledFullSwipe = false

    private var active: Bool { group.active == instance }
    private var visible: CGFloat { active ? offset : 0 }
    private var reveal: CGFloat { min(80, width * 0.46) }
    private var pinOnLeft: Bool { direction == .leftToRight }
    private var showingPin: Bool { (visible > 0) == pinOnLeft }
    private var animation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.18) }

    @ViewBuilder func body(content: Content) -> some View {
        switch frame {
        case .grouped:
            card(content.padding(.horizontal, 18).padding(.vertical, isFolder ? 0 : 8),
                 minHeight: isFolder ? 50 : 0)
                .listRowInsets(EdgeInsets())
        case .column(let first, let last):
            let face = content.padding(.horizontal, 8).padding(.vertical, 5)
            card(face, minHeight: isFolder ? 44 : 0)
                .clipShape(outline(first: first, last: last))
                .padding(.horizontal, 8)
                .listRowInsets(EdgeInsets())
        case .iPadNote:
            let face = content.padding(.horizontal, 10).padding(.vertical, 3)
            card(face, minHeight: 0)
                .clipShape(RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
        case .sidebar:
            card(content.padding(.horizontal, 16), minHeight: 44)
                .listRowInsets(EdgeInsets())
        }
    }

    private func outline(first: Bool, last: Bool) -> UnevenRoundedRectangle {
        let top = first ? AppLayout.cornerRadius : 0
        let bottom = last ? AppLayout.cornerRadius : 0
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                      bottomTrailingRadius: bottom, topTrailingRadius: top)
    }

    private func card<Face: View>(_ face: Face, minHeight: CGFloat) -> some View {
        let distance = visible
        let radius = min(AppLayout.cornerRadius, abs(distance))
        let action = showingPin ? pin : trash
        let destructive = surfaces.color(for: .destructive)
        let underlay = showingPin ? Color(red: 1, green: 0.8, blue: 0)
            : (destructive ?? Color(red: 0.86, green: 0.17, blue: 0.20))
        let iconColor: Color = showingPin ? .black : (destructive == nil ? .white : surfaces.workspace)
        return face
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .accessibilityActions {
                if let pin { Button(pin.title) { invoke(pin) } }
                Button(trash.title) { invoke(trash) }
            }
            .overlay {
                if distance != 0 {
                    Color.clear.contentShape(.rect).onTapGesture { settle(at: 0) }
                        .accessibilityHidden(true)
                }
            }
            .offset(x: distance)
            .background {
                if distance != 0 {
                    SwipeUnderlay(offset: distance, radius: radius, color: underlay)
                }
            }
            .overlay(alignment: showingPin ? .leading : .trailing) {
                if distance != 0, let action {
                    Button { invoke(action) } label: {
                        Image(systemName: action.icon)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(iconColor)
                            .frame(width: abs(distance))
                            .frame(maxHeight: .infinity)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(action.title)
                    .accessibilityIdentifier(action.identifier)
                }
            }
            .clipped()
            .background {
                IOSLibraryRowPan(enabled: true,
                              canSwipeLeading: distance != 0 || !pinOnLeft || pin != nil,
                              canSwipeTrailing: distance != 0 || pinOnLeft || pin != nil,
                              onBegan: begin, onChanged: change, onEnded: end,
                              onCancelled: { if active { settle(at: start) } },
                              onOutsidePress: active ? { if active { settle(at: 0) } } : nil)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onDisappear { if active { group.active = nil } }
    }

    private func begin() {
        start = visible
        offset = start
        signaledFullSwipe = false
        group.active = instance
    }

    private func position(_ translation: CGFloat) -> CGFloat {
        let left = start < 0 || (pinOnLeft && pin == nil) ? 0 : width
        let right = start > 0 || (!pinOnLeft && pin == nil) ? 0 : -width
        return min(left, max(right, start + translation))
    }

    private func change(_ translation: CGFloat) {
        guard active else { return }
        offset = position(translation)
        if let action = fullSwipeAction(at: offset) { signalFullSwipe(action) }
    }

    private func end(_ translation: CGFloat, _ velocity: CGFloat) {
        guard active, width > 0 else { return }
        let final = position(translation)
        if let action = fullSwipeAction(at: final) {
            signalFullSwipe(action)
            invoke(action, withFeedback: false)
        } else {
            let projected = position(translation + min(18, max(-18, velocity * 0.045)))
            let destination = abs(projected) > reveal / 2 ? (projected > 0 ? reveal : -reveal) : 0
            if start == 0 && destination != 0 && !signaledFullSwipe { AppHaptics.play(.selection) }
            settle(at: destination)
        }
    }

    private func fullSwipeAction(at position: CGFloat) -> LibrarySwipeAction? {
        guard abs(position) >= max(width * 0.72, reveal + 24) else { return nil }
        return (position > 0) == pinOnLeft ? pin : trash
    }

    private func signalFullSwipe(_ action: LibrarySwipeAction) {
        guard !signaledFullSwipe else { return }
        signaledFullSwipe = true
        AppHaptics.play(action.feedback)
    }

    private func settle(at value: CGFloat) {
        withAnimation(animation) {
            offset = value
            if value == 0 && active { group.active = nil }
        }
    }

    private func invoke(_ action: LibrarySwipeAction, withFeedback: Bool = true) {
        settle(at: 0)
        if action.perform() && withFeedback { AppHaptics.play(action.feedback) }
    }
}
#endif
