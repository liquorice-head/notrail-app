import SwiftUI

enum NoteEditorPanelMetrics {
    static let horizontalInset: CGFloat = 16
    #if os(iOS)
    static let textToolbarHeight: CGFloat = 50
    #else
    static let textToolbarHeight: CGFloat = 44
    #endif

    static var menuCornerRadius: CGFloat { textToolbarHeight / 2 }

    static func maximumHeight(in viewport: CGSize, toolbarHeight: CGFloat, spacing: CGFloat, bottomInset: CGFloat) -> CGFloat {
        let topInset: CGFloat = 10
        return max(0, viewport.height - toolbarHeight - spacing - bottomInset - topInset)
    }
}

struct NoteMenuExpansion: Transition {
    let source: CGRect

    func body(content: Content, phase: TransitionPhase) -> some View {
        let expanded = phase.isIdentity || source.isEmpty
        content.visualEffect { view, geometry in
            let destination = geometry.frame(in: .global)
            return view
                .scaleEffect(x: expanded ? 1 : source.width / max(1, destination.width),
                             y: expanded ? 1 : source.height / max(1, destination.height))
                .offset(x: expanded ? 0 : source.midX - destination.midX,
                        y: expanded ? 0 : source.midY - destination.midY)
        }
    }
}

struct NoteEditorPanelDismissal: View {
    let dismiss: () -> Void

    var body: some View {
        Button(action: dismiss) {
            Color.clear.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityHidden(true)
    }
}

struct NoteEditorActionPanel<Actions: View>: View {
    let width: CGFloat
    let height: CGFloat
    let id: String
    var usesGlass = false
    @ViewBuilder let actions: Actions
    var body: some View {
        NoteEditorPanel(width: width, height: height, id: id, usesGlass: usesGlass) {
            VStack(alignment: .leading, spacing: 2) {
                actions
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(NoteEditorPanelRowStyle())
            .padding(6)
        }
    }
}

struct NoteEditorPanel<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    let id: String
    var usesGlass = false
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme
    @State private var contentHeight: CGFloat?

    var body: some View {
        if width > 0 && height > 0 {
            let shape = RoundedRectangle(cornerRadius: NoteEditorPanelMetrics.menuCornerRadius)
            let panel = ScrollView {
                content
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.never)
            .frame(width: width, height: min(height, contentHeight ?? height))
            .clipShape(shape)
            .accessibilityIdentifier(id)
            Group {
                if usesGlass {
                    panel.glassEffect(.regular, in: shape)
                } else {
                    panel
                        .background(colorScheme == .dark ? Color(white: 0.17) : Color(white: 0.98), in: shape)
                        .overlay { shape.strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
                        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                }
            }
            .opacity(contentHeight == nil ? 0 : 1)
            .allowsHitTesting(contentHeight != nil)
        }
    }
}

struct NoteEditorPanelRowStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelReservedIconWidth(24)
            .font(.body)
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .lineLimit(2)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .background(configuration.isPressed ? Color.primary.opacity(0.12) : .clear,
                        in: .rect(cornerRadius: AppLayout.cornerRadius))
            .contentShape(.rect)
    }
}
