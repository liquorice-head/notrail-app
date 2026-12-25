import CoreText
import NotesCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum NoteBlockStyle: String, CaseIterable, Identifiable {
    case body, title, heading, subheading, quote, code

    var id: Self { self }
    var label: LocalizedStringKey {
        switch self {
        case .body: "Body"
        case .title: "Title"
        case .heading: "Heading"
        case .subheading: "Subheading"
        case .quote: "Quote"
        case .code: "Code Block"
        }
    }

    var symbol: String {
        switch self {
        case .body: "text.alignleft"
        case .title: "textformat.size.larger"
        case .heading: "textformat"
        case .subheading: "textformat.size.smaller"
        case .quote: "quote.opening"
        case .code: "chevron.left.forwardslash.chevron.right"
        }
    }

    var kind: MarkdownBlock.Kind {
        switch self {
        case .body: .paragraph
        case .title: .heading(1)
        case .heading: .heading(2)
        case .subheading: .heading(3)
        case .quote: .quote
        case .code: .code
        }
    }

    init?(_ kind: MarkdownBlock.Kind) {
        switch kind {
        case .paragraph: self = .body
        case .heading(1): self = .title
        case .heading(2): self = .heading
        case .heading: self = .subheading
        case .quote: self = .quote
        case .code: self = .code
        default: return nil
        }
    }
}

enum NoteTextSize: Int, CaseIterable, Sendable {
    case small = 13
    case regular = 17
    case large = 21
    case extraLarge = 25

    var font: Font {
        switch self {
        case .small: .footnote
        case .regular: .body
        case .large: .title3
        case .extraLarge: .title2
        }
    }
}

enum NoteInlineStyle: String, CaseIterable, Identifiable {
    case bold, italic, underline, strikethrough, monospaced

    var id: Self { self }
    var label: LocalizedStringKey {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .underline: "Underline"
        case .strikethrough: "Strikethrough"
        case .monospaced: "Monospaced"
        }
    }

    var symbol: String { self == .monospaced ? "chevron.left.forwardslash.chevron.right" : rawValue }

}

extension MarkdownParagraphLayout.Alignment {
    var label: LocalizedStringKey {
        switch self {
        case .left: "Align Left"
        case .center: "Align Center"
        case .right: "Align Right"
        }
    }

    var symbol: String {
        switch self {
        case .left: "text.alignleft"
        case .center: "text.aligncenter"
        case .right: "text.alignright"
        }
    }

    func textAlignment(in direction: LayoutDirection) -> TextAlignment {
        switch self {
        case .left: direction == .leftToRight ? .leading : .trailing
        case .center: .center
        case .right: direction == .leftToRight ? .trailing : .leading
        }
    }

    func frameAlignment(in direction: LayoutDirection) -> Alignment {
        switch textAlignment(in: direction) {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

extension MarkdownParagraphLayout.LineSpacing {
    var label: LocalizedStringKey {
        switch self {
        case .single: "Single"
        case .oneAndAHalf: "1.5 Lines"
        case .double: "Double"
        }
    }

    var lineHeight: AttributedString.LineHeight? {
        switch self {
        case .single: nil
        case .oneAndAHalf: .multiple(factor: 1.5)
        case .double: .multiple(factor: 2)
        }
    }
}

struct NoteFormatIcon: View {
    @Environment(\.appSurfacePalette) private var surfaces
    let title: LocalizedStringKey
    let symbol: String
    var active = false

    var body: some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(surfaces.color(for: .text) ?? .primary))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
    }
}

struct NoteParagraphControls: View {
    let layout: MarkdownParagraphLayout
    let idPrefix: String
    let onAlignment: () -> Void
    let onSpacing: () -> Void
    let onChange: (MarkdownParagraphLayout) -> Void

    var body: some View {
        Button(action: onAlignment) {
            NoteFormatIcon(title: "Alignment", symbol: layout.alignment.symbol, active: layout.alignment != .left)
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .accessibilityValue(Text(layout.alignment.label))
        .accessibilityIdentifier("\(idPrefix)-alignment")

        Button(action: onSpacing) {
            NoteFormatIcon(title: "Line Spacing", symbol: "arrow.up.and.down.text.horizontal",
                           active: layout.spacing != .single)
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .accessibilityValue(Text(layout.spacing.label))
        .accessibilityIdentifier("\(idPrefix)-spacing")

        Button {
            change { $0.changeIndent(by: -1) }
        } label: {
            NoteFormatIcon(title: "Decrease Indent", symbol: "decrease.indent")
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .disabled(layout.indent == 0)
        .accessibilityIdentifier("\(idPrefix)-outdent")

        Button {
            change { $0.changeIndent(by: 1) }
        } label: {
            NoteFormatIcon(title: "Increase Indent", symbol: "increase.indent")
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .disabled(layout.indent == MarkdownParagraphLayout.maximumIndent)
        .accessibilityIdentifier("\(idPrefix)-indent")
    }

    private func change(_ update: (inout MarkdownParagraphLayout) -> Void) {
        var value = layout
        update(&value)
        onChange(value)
    }
}

enum NoteHighlight: Int, CaseIterable, Identifiable {
    case yellow = 0xF0BE00
    case green = 0x35C759
    case blue = 0x42A5F5
    case pink = 0xF260A1

    private static let alpha = 0x59

    var id: Self { self }
    var label: LocalizedStringKey {
        switch self {
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Light Blue"
        case .pink: "Pink"
        }
    }

    var color: Color {
        Color(
            red: Double(rawValue >> 16) / 255,
            green: Double((rawValue >> 8) & 255) / 255,
            blue: Double(rawValue & 255) / 255,
            opacity: Double(Self.alpha) / 255
        )
    }

    var cssColor: String { String(format: "#%06X%02X", rawValue, Self.alpha) }

    @MainActor static func matching(_ color: Color?) -> Self? {
        guard let color else { return nil }
        return allCases.first { $0.color == color || $0.cssColor == NoteInlineText.cssColor(color) }
    }
}

struct NoteFormattingPanel: View {
    enum Page { case main, size, textColor, highlight, alignment, spacing }

    let current: NoteBlockStyle?
    var activeStyles: Set<NoteInlineStyle> = []
    var size: Double?
    var highlight: NoteHighlight?
    var textColor: Color?
    var customHighlightColor: Color?
    var allowsInline = true
    var inlineStyles = NoteInlineStyle.allCases
    var showsLink = true
    var paragraphLayout: MarkdownParagraphLayout?
    let onBlock: (NoteBlockStyle) -> Void
    let onInline: (NoteInlineStyle) -> Void
    let onSize: (Double) -> Void
    let onHighlight: (NoteHighlight?) -> Void
    let onLink: () -> Void
    let onParagraphLayout: (MarkdownParagraphLayout) -> Void
    var onTextColor: (Color?) -> Void = { _ in }
    let dismiss: () -> Void
    @Binding var page: Page

    var body: some View {
        switch page {
        case .main:
            menuContent
        case .size:
            NotePointSizePicker(size: size, back: { page = .main }) { value in
                choose { onSize(value) }
            }
        case .textColor:
            options("Text Color") { textColors.choices }
        case .highlight:
            options("Highlight") { highlights.choices }
        case .alignment:
            options("Alignment") {
                if let paragraphLayout {
                    ForEach(MarkdownParagraphLayout.Alignment.allCases, id: \.self) { alignment in
                        Button {
                            var updated = paragraphLayout
                            updated.alignment = alignment
                            choose { onParagraphLayout(updated) }
                        } label: {
                            Label(alignment.label, systemImage: paragraphLayout.alignment == alignment ? "checkmark" : alignment.symbol)
                        }
                        .accessibilityIdentifier("paragraph-align-\(alignment.rawValue)")
                    }
                }
            }
        case .spacing:
            options("Line Spacing") {
                if let paragraphLayout {
                    ForEach(MarkdownParagraphLayout.LineSpacing.allCases, id: \.self) { spacing in
                        Button {
                            var updated = paragraphLayout
                            updated.spacing = spacing
                            choose { onParagraphLayout(updated) }
                        } label: {
                            Label(spacing.label, systemImage: paragraphLayout.spacing == spacing ? "checkmark" : "arrow.up.and.down.text.horizontal")
                        }
                        .accessibilityIdentifier("paragraph-spacing-\(spacing.rawValue)")
                    }
                }
            }
        }
    }

    private var textColors: NoteTextColorMenu {
        NoteTextColorMenu(color: textColor, onOpen: { page = .textColor }) { value in choose { onTextColor(value) } }
    }

    private var highlights: NoteHighlightMenu {
        NoteHighlightMenu(highlight: highlight, customColor: customHighlightColor,
                          onOpen: { page = .highlight }) { value in choose { onHighlight(value) } }
    }

    private func options<Choices: View>(_ title: LocalizedStringKey, @ViewBuilder choices: () -> Choices) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                page = .main
            } label: {
                Label(title, systemImage: "chevron.backward")
                    .font(.headline)
            }
            .accessibilityIdentifier("format-options-back")
            Divider()
            choices()
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(NoteEditorPanelRowStyle())
        .padding(6)
    }

    private var menuContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Format").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 1) {
                ForEach(NoteBlockStyle.allCases) { style in
                    Button {
                        choose { onBlock(style) }
                    } label: {
                        HStack(spacing: 10) {
                            Label(style.label, systemImage: style.symbol)
                                .labelReservedIconWidth(24)
                            Spacer(minLength: 4)
                            if current == style {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                        .frame(minHeight: 38)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("format-block-\(style.rawValue)")
                    .accessibilityAddTraits(current == style ? .isSelected : [])
                }
            }
            if allowsInline {
                Divider()
                HStack(spacing: 2) {
                    ForEach(inlineStyles) { style in
                        Button {
                            choose { onInline(style) }
                        } label: {
                            Image(systemName: style.symbol)
                                .font(.body.weight(.medium))
                                .foregroundStyle(activeStyles.contains(style) ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(style.label)
                        .accessibilityIdentifier("format-inline-\(style.rawValue)")
                        .accessibilityAddTraits(activeStyles.contains(style) ? .isSelected : [])
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    textColors
                    highlights
                    Button {
                        page = .size
                    } label: {
                        HStack {
                            Label("Text Size", systemImage: "textformat.size")
                            Spacer()
                            if let size {
                                Text("\(size.formatted()) pt").foregroundStyle(.secondary)
                            } else {
                                Text("Mixed Sizes").foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                        .frame(minHeight: 34)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("format-size")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let paragraphLayout {
                Divider()
                HStack(spacing: 2) {
                    NoteParagraphControls(layout: paragraphLayout, idPrefix: "format-paragraph",
                                          onAlignment: { page = .alignment }, onSpacing: { page = .spacing }) { value in
                        choose { onParagraphLayout(value) }
                    }
                    if showsLink {
                        Button { choose(onLink) } label: {
                            NoteFormatIcon(title: "Link", symbol: "link")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
    }

    private func choose(_ action: () -> Void) {
        dismiss()
        action()
    }
}

struct NoteHighlightMenu: View {
    let highlight: NoteHighlight?
    var customColor: Color?
    let onOpen: () -> Void
    let onChange: (NoteHighlight?) -> Void

    @ViewBuilder var choices: some View {
        ForEach(NoteHighlight.allCases) { choice in
            Button { onChange(choice) } label: {
                Label(choice.label, systemImage: choice == highlight ? "checkmark" : "highlighter")
            }
        }
        Divider()
        Button("No Highlight", systemImage: "circle.slash") { onChange(nil) }
    }

    var body: some View {
        Button(action: onOpen) {
            HStack {
                Label("Highlight", systemImage: "highlighter")
                Spacer()
                if let color = highlight?.color ?? customColor {
                    Circle().fill(color).frame(width: 12, height: 12).accessibilityHidden(true)
                    if let highlight { Text(highlight.label).foregroundStyle(.secondary) }
                    else { Text("Other Color").foregroundStyle(.secondary) }
                }
            }
            .font(.subheadline)
            .frame(minHeight: 34)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(highlight.map { Text($0.label) } ?? Text(LocalizedStringKey(customColor == nil ? "No Highlight" : "Other Color")))
        .accessibilityIdentifier("format-highlight")
    }
}

struct NoteTextColorMenu: View {
    let color: Color?
    let onOpen: () -> Void
    let onChange: (Color?) -> Void
    private let colors: [(String, LocalizedStringKey)] = [
        ("#D70015FF", "Red"), ("#FF9230FF", "Orange"), ("#FBB827FF", "Yellow"),
        ("#E4AF0AFF", "Gold"), ("#00DAC3FF", "Mint"), ("#007AFFFF", "Blue"), ("#DB34F2FF", "Violet Text Color")
    ]
    @ViewBuilder var choices: some View {
        ForEach(colors.indices, id: \.self) { index in
            let choice = colors[index]
            Button { onChange(NoteInlineText.color(fromCSS: choice.0)) } label: {
                Label(choice.1, systemImage: NoteInlineText.cssColor(color) == choice.0 ? "checkmark" : "circle.fill")
            }
        }
        Divider()
        Button("Default Color", systemImage: "circle.slash") { onChange(nil) }
    }

    var body: some View {
        Button(action: onOpen) {
            HStack {
                Label("Text Color", systemImage: "textformat")
                Spacer()
                if let color { Circle().fill(color).frame(width: 12, height: 12).accessibilityHidden(true) }
            }
            .font(.subheadline)
            .frame(minHeight: 34)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("format-text-color")
        .accessibilityValue(Text(verbatim: NoteInlineText.cssColor(color) ?? ""))
    }
}

private struct NotePointSizePicker: View {
    let back: () -> Void
    let onChange: (Double) -> Void
    fileprivate static let cellWidth: CGFloat = 48
    private static let wholePointSizes = (6...288).map(Double.init)
    private let values: [Double]
    @State private var centered: Double?
    #if os(macOS)
    @State private var wheelOffset: CGFloat = 0
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(size: Double?, back: @escaping () -> Void, onChange: @escaping (Double) -> Void) {
        self.back = back
        self.onChange = onChange
        let initial = size ?? Double(NoteNativeFont.preferredFont(forTextStyle: .body).pointSize)
        if initial.rounded() == initial, (6...288).contains(initial) {
            values = Self.wholePointSizes
        } else {
            // Imported notes can contain fractional point sizes.
            values = (Self.wholePointSizes + [initial]).sorted()
        }
        _centered = State(initialValue: initial)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Button(action: back) {
                    Image(systemName: "chevron.backward")
                        .frame(width: 34, height: 40)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Back")
                .accessibilityIdentifier("format-size-back")
                Text("Text Size").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    if let centered { onChange(centered) }
                } label: {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .background(.tint.opacity(0.15), in: .circle)
                        .foregroundStyle(.tint)
                        .frame(width: 40, height: 40)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Apply")
                .accessibilityValue(Text("\((centered ?? 0).formatted()) pt"))
                .accessibilityIdentifier("format-size-apply")
            }
            .padding(.horizontal, 6)
            GeometryReader { geometry in
                let cellWidth = Self.cellWidth
                let middle = geometry.size.width / 2
                ZStack {
                    RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                        .fill(.tint.opacity(0.10))
                        .frame(width: cellWidth, height: 64)
                        .accessibilityHidden(true)
                    #if os(macOS)
                    ForEach(-3...3, id: \.self) { step in
                        let item = index + step
                        if values.indices.contains(item) {
                            let distance = CGFloat(step) - wheelOffset / cellWidth
                            number(values[item], isSelected: step == 0)
                                .rotation3DEffect(.degrees(reduceMotion ? 0 : -17 * Double(distance)), axis: (x: 0, y: 1, z: 0))
                                .scaleEffect(1 - min(abs(distance), 3) * 0.075)
                                .opacity(1 - min(Double(abs(distance)), 3) * 0.23)
                                .position(x: middle + distance * cellWidth, y: geometry.size.height / 2 - 5)
                        }
                    }
                    .accessibilityHidden(true)
                    MacSizeWheelInput(onScroll: scroll, onSettle: settle, onStep: step)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Text Size")
                        .accessibilityValue(Text("\((centered ?? values[0]).formatted()) pt"))
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: step(1)
                            case .decrement: step(-1)
                            @unknown default: break
                            }
                        }
                        .accessibilityIdentifier("format-size-wheel")
                    #else
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            ForEach(values, id: \.self) { value in
                                Button {
                                    withAnimation(reduceMotion ? nil : .snappy) { centered = value }
                                } label: {
                                    number(value, isSelected: value == centered)
                                        .frame(width: cellWidth, height: 64)
                                        .padding(.bottom, 10)
                                        .contentShape(.rect)
                                }
                                .visualEffect { content, proxy in
                                    let distance = (proxy.frame(in: .named("font-size-drum")).midX - middle) / cellWidth
                                    let magnitude = min(abs(distance), 3)
                                    return content
                                        .rotation3DEffect(.degrees(reduceMotion ? 0 : Double(max(-3, min(3, distance))) * -17),
                                                          axis: (x: 0, y: 1, z: 0))
                                        .scaleEffect(1 - magnitude * 0.075)
                                        .opacity(1 - Double(magnitude) * 0.23)
                                }
                                .accessibilityLabel(Text("\(value.formatted()) pt"))
                                .accessibilityAddTraits(value == centered ? .isSelected : [])
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .contentMargins(.horizontal, max(0, middle - cellWidth / 2), for: .scrollContent)
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.viewAligned(limitBehavior: .never, anchor: .center))
                    .scrollPosition(id: $centered, anchor: .center)
                    .accessibilityIdentifier("format-size-wheel")
                    #endif
                    Text("pt")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .offset(y: 16)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .clipped()
                .coordinateSpace(name: "font-size-drum")
            }
            .frame(height: 74)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }

    private func number(_ size: Double, isSelected: Bool) -> some View {
        Text(verbatim: size.formatted())
            .font(.system(size: 23, weight: isSelected ? .semibold : .regular))
            .monospacedDigit()
            .minimumScaleFactor(0.56)
            .lineLimit(1)
            .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .frame(width: Self.cellWidth)
    }

    #if os(macOS)
    private var index: Int { centered.flatMap { values.firstIndex(of: $0) } ?? 0 }

    private func scroll(_ delta: CGFloat) {
        let proposed = CGFloat(index) + (wheelOffset + delta) / Self.cellWidth
        let position = min(max(proposed, 0), CGFloat(values.count - 1))
        let nearest = Int(position.rounded())
        centered = values[nearest]
        wheelOffset = (position - CGFloat(nearest)) * Self.cellWidth
    }

    private func settle() {
        withAnimation(reduceMotion ? nil : .snappy) { wheelOffset = 0 }
    }

    private func step(_ delta: Int) {
        centered = values[min(max(index + delta, 0), values.count - 1)]
        wheelOffset = 0
    }
    #endif
}

#if os(macOS)
private struct MacSizeWheelInput: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void
    let onSettle: () -> Void
    let onStep: (Int) -> Void

    final class Wheel: NSView {
        var input: MacSizeWheelInput?
        private var startX: CGFloat = 0
        private var lastX: CGFloat = 0
        private var dragged = false
        private var settle: Task<Void, Never>?
        override var acceptsFirstResponder: Bool { true }
        override func mouseDown(with event: NSEvent) {
            settle?.cancel()
            window?.makeFirstResponder(self)
            startX = event.locationInWindow.x
            lastX = startX
            dragged = false
        }
        override func mouseDragged(with event: NSEvent) {
            let x = event.locationInWindow.x
            if abs(x - startX) > 2 { dragged = true }
            input?.onScroll(lastX - x)
            lastX = x
        }
        override func mouseUp(with event: NSEvent) {
            if dragged { input?.onSettle() }
            else {
                let point = convert(event.locationInWindow, from: nil)
                input?.onStep(Int(((point.x - bounds.midX) / NotePointSizePicker.cellWidth).rounded()))
            }
        }
        override func scrollWheel(with event: NSEvent) {
            let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
            if event.hasPreciseScrollingDeltas {
                input?.onScroll(-delta)
                settle?.cancel()
                settle = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                    self?.input?.onSettle()
                }
            } else if delta != 0 {
                input?.onStep(delta < 0 ? 1 : -1)
            }
        }
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: input?.onStep(-1)
            case 124: input?.onStep(1)
            default: super.keyDown(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> Wheel { Wheel() }
    func updateNSView(_ view: Wheel, context: Context) { view.input = self }
}
#endif

@MainActor
enum NoteInlineText {
    private static let tagPattern = /<\/?(?:u|strong|b|em|i|del|s|strike|code|span|mark|font|a|br)(?:\s+[^<>]*)?\/?>/
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private struct Typeface: Hashable, Sendable {
        var size: NoteTextSize = .regular
        var pointSize: Double?
        var family: String?
        var bold = false
        var italic = false
        var code = false

        var font: Font {
            let base: Font
            if let family { base = .custom(family, size: pointSize ?? Double(size.rawValue)) }
            else if let pointSize { base = .system(size: pointSize) }
            else { base = size.font }
            return (code ? base.monospaced() : base).bold(bold).italic(italic)
        }

        static func from(_ attributes: AttributeContainer) -> Typeface {
            if let stored = attributes[TypefaceAttribute.self] { return stored }
            guard let font = attributes.font else { return Typeface() }
            for size in NoteTextSize.allCases {
                for bold in [false, true] {
                    for italic in [false, true] {
                        for code in [false, true] {
                            let type = Typeface(size: size, bold: bold, italic: italic, code: code)
                            if type.font == font { return type }
                        }
                    }
                }
            }
            return Typeface()
        }

        func apply(to attributes: inout AttributeContainer) {
            attributes.font = font
            attributes[TypefaceAttribute.self] = self
        }
    }

    private enum TypefaceAttribute: AttributedStringKey {
        typealias Value = Typeface
        static let name = "com.liquorice.notrail.typeface"
    }

    private enum EmphasisAttribute: AttributedStringKey {
        typealias Value = Int
        static let name = "com.liquorice.notrail.apple-notes-emphasis"
    }

    private enum ListMarkerAttribute: AttributedStringKey {
        typealias Value = String
        static let name = "com.liquorice.notrail.list-marker"
    }

    private enum SystemForegroundAttribute: AttributedStringKey {
        typealias Value = Bool
        static let name = "com.liquorice.notrail.apple-notes-system-foreground"
    }
    private enum SourceForegroundAttribute: AttributedStringKey {
        typealias Value = String
        static let name = "com.liquorice.notrail.source-foreground"
    }
    private enum SourceBackgroundAttribute: AttributedStringKey {
        typealias Value = String
        static let name = "com.liquorice.notrail.source-background"
    }
    private enum CellAlignmentAttribute: AttributedStringKey {
        typealias Value = String
        static let name = "com.liquorice.notrail.cell-alignment"
    }

    private struct HTMLStyle {
        var name: String
        var emphasis: Int?
        var systemForeground: Bool?
        var listMarker: String?
        var alignment: String?
        var link: URL?
        var foreground: String?
        var background: String?
        var pointSize: Double?
        var family: String?
        var bold = false
        var italic = false
        var code = false
        var underline = false
        var strike = false
    }

    /// Only inert, explicitly supported inline styles are interpreted. Unknown
    /// markup stays visible rather than being silently discarded.
    private static func htmlTag(_ tag: String) -> (closing: Bool, style: HTMLStyle)? {
        guard tag.first == "<", tag.last == ">" else { return nil }
        var inner = String(tag.dropFirst().dropLast())
        let closing = inner.hasPrefix("/")
        if closing { inner.removeFirst() }
        let name = String(inner.prefix { $0.isLetter }).lowercased()
        let tail = String(inner.dropFirst(name.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        let aliases = ["b": "strong", "i": "em", "s": "del", "strike": "del"]
        var style = HTMLStyle(name: aliases[name] ?? name)
        if closing { return tail.isEmpty ? (true, style) : nil }
        switch style.name {
        case "strong": style.bold = true
        case "em": style.italic = true
        case "u": style.underline = true
        case "del": style.strike = true
        case "code": style.code = true
        case "span", "mark", "font", "a": break
        default: return nil
        }
        if tail.isEmpty { return (false, style) }
        guard ["span", "mark", "font", "a"].contains(style.name),
              let expression = try? NSRegularExpression(pattern: #"([a-zA-Z-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')"#) else { return nil }
        let raw = tail as NSString
        let matches = expression.matches(in: tail, range: NSRange(location: 0, length: raw.length))
        var end = 0
        for match in matches {
            guard raw.substring(with: NSRange(location: end, length: match.range.location - end)).allSatisfy(\.isWhitespace) else { return nil }
            let key = raw.substring(with: match.range(at: 1)).lowercased()
            let range = match.range(at: 2).location == NSNotFound ? match.range(at: 3) : match.range(at: 2)
            let value = raw.substring(with: range)
            if key == "style" {
                for declaration in value.split(separator: ";") {
                    let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    guard parts.count == 2 else { return nil }
                    switch parts[0].lowercased() {
                    case "--apple-notes-list-marker": guard ["dash", "disc"].contains(parts[1]) else { return nil }; style.listMarker = parts[1]
                    case "--apple-notes-emphasis-system-foreground": guard parts[1] == "1" else { return nil }; style.systemForeground = true
                    case "text-align": guard ["left", "center", "right"].contains(parts[1]) else { return nil }; style.alignment = parts[1]
                    case "--apple-notes-emphasis": guard let id = Int(parts[1]), (0...16).contains(id) else { return nil }; style.emphasis = id
                    case "color": guard let color = canonicalColor(parts[1]) else { return nil }; style.foreground = color
                    case "background-color": guard let color = canonicalColor(parts[1]) else { return nil }; style.background = color
                    case "font-size":
                        let unit = parts[1].lowercased()
                        guard unit.hasSuffix("px"), let size = Double(unit.dropLast(2)), size.isFinite, (6...288).contains(size) else { return nil }
                        style.pointSize = size
                    case "font-family": guard let family = safeFontFamily(parts[1]) else { return nil }; style.family = family
                    case "font-weight":
                        guard ["normal", "bold", "bolder", "400", "500", "600", "700", "800", "900"].contains(parts[1].lowercased()) else { return nil }
                        style.bold = ["bold", "bolder", "600", "700", "800", "900"].contains(parts[1].lowercased())
                    case "font-style": guard ["normal", "italic", "oblique"].contains(parts[1].lowercased()) else { return nil }; style.italic = parts[1].lowercased() != "normal"
                    case "text-decoration":
                        let values = parts[1].lowercased().split(separator: " ")
                        guard values.allSatisfy({ ["none", "underline", "line-through"].contains($0) }) else { return nil }
                        style.underline = values.contains("underline"); style.strike = values.contains("line-through")
                    default: return nil
                    }
                }
            } else if style.name == "a", key == "href" {
                let address = value.replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
                guard let url = URL(string: address), !address.isEmpty,
                      !["javascript", "data", "vbscript"].contains(url.scheme?.lowercased() ?? "") else { return nil }
                // These are inert link attributes, never fetched or executed by
                // the parser. Preserve original relative/file/custom app links.
                style.link = url
            } else if style.name == "font", key == "color" {
                guard let color = canonicalColor(value) else { return nil }; style.foreground = color
            } else if style.name == "font", key == "face" {
                guard let family = safeFontFamily(value) else { return nil }; style.family = family
            } else { return nil }
            end = NSMaxRange(match.range)
        }
        guard !matches.isEmpty, raw.substring(from: end).allSatisfy(\.isWhitespace) else { return nil }
        if let family = style.family {
            if family.localizedCaseInsensitiveContains("monospaced") || family.localizedCaseInsensitiveContains("courier") { style.code = true }
            if family.hasPrefix(".AppleSystem") || family.hasPrefix(".SFUI") {
                if family.localizedCaseInsensitiveContains("bold") { style.bold = true }
                style.family = nil
            }
        }
        return (false, style)
    }

    private static func safeFontFamily(_ value: String) -> String? {
        let family = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        guard !family.isEmpty, family.count <= 80,
              family.allSatisfy({ $0.isLetter || $0.isNumber || " ._-".contains($0) }) else { return nil }
        return family
    }

    static func canonicalColor(_ value: String) -> String? {
        let hex = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard hex.hasPrefix("#"), [7, 9].contains(hex.count), UInt32(hex.dropFirst(), radix: 16) != nil else { return nil }
        return hex.count == 7 ? hex + "FF" : hex
    }

    static func color(fromCSS value: String) -> Color? {
        guard let canonical = canonicalColor(value), let rgba = UInt32(canonical.dropFirst(), radix: 16) else { return nil }
        return Color(.sRGB, red: Double(rgba >> 24) / 255, green: Double((rgba >> 16) & 255) / 255,
                     blue: Double((rgba >> 8) & 255) / 255, opacity: Double(rgba & 255) / 255)
    }

    static func cssColor(_ color: Color?) -> String? {
        guard let color else { return nil }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if os(macOS)
        guard let native = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        native.getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        #endif
        func byte(_ component: CGFloat) -> Int { Int((min(1, max(0, component)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X%02X", byte(r), byte(g), byte(b), byte(a))
    }

    static func listMarker(in attributes: AttributeContainer) -> String? {
        switch attributes[ListMarkerAttribute.self] {
        case "dash": "–"
        case "disc": "●"
        default: nil
        }
    }

    static func listMarker(in source: String) -> String? {
        let text = render(source, forEditing: true)
        if let value = text.runs.compactMap({ listMarker(in: $0.attributes) }).first { return value }
        // Empty imported list items still carry their source list provenance.
        for match in source.matches(of: tagPattern) {
            if let style = htmlTag(String(match.output))?.style, let marker = style.listMarker {
                return marker == "dash" ? "–" : "●"
            }
        }
        return nil
    }

    static func emphasis(in attributes: AttributeContainer) -> Int? { attributes[EmphasisAttribute.self] }
    static func setEmphasis(_ id: Int?, in attributes: inout AttributeContainer) { attributes[EmphasisAttribute.self] = id }
    static func alignment(in attributes: AttributeContainer) -> MarkdownParagraphLayout.Alignment? {
        attributes[CellAlignmentAttribute.self].flatMap(MarkdownParagraphLayout.Alignment.init(rawValue:))
    }
    static func setTextColor(_ color: Color?, in attributes: inout AttributeContainer) {
        attributes.foregroundColor = color
        attributes[SystemForegroundAttribute.self] = nil
        attributes[SourceForegroundAttribute.self] = nil
    }
    static func setHighlight(_ color: Color?, in attributes: inout AttributeContainer) {
        if attributes[SystemForegroundAttribute.self] == true {
            attributes.foregroundColor = nil
            attributes[SourceForegroundAttribute.self] = nil
        }
        attributes.backgroundColor = color
        attributes[EmphasisAttribute.self] = nil
        attributes[SystemForegroundAttribute.self] = nil
        attributes[SourceBackgroundAttribute.self] = nil
    }

    static func nativeMetadata(in attributes: AttributeContainer) -> [NSAttributedString.Key: Any] {
        var values: [NSAttributedString.Key: Any] = [:]
        if let value = attributes[EmphasisAttribute.self] { values[.init(EmphasisAttribute.name)] = value }
        if let value = attributes[SystemForegroundAttribute.self] { values[.init(SystemForegroundAttribute.name)] = value }
        if let value = attributes[SourceForegroundAttribute.self] { values[.init(SourceForegroundAttribute.name)] = value }
        if let value = attributes[SourceBackgroundAttribute.self] { values[.init(SourceBackgroundAttribute.name)] = value }
        if let value = attributes[CellAlignmentAttribute.self] { values[.init(CellAlignmentAttribute.name)] = value }
        if let value = attributes[ListMarkerAttribute.self] { values[.init(ListMarkerAttribute.name)] = value }
        return values
    }
    static func restoreNativeMetadata(_ values: [NSAttributedString.Key: Any], in attributes: inout AttributeContainer) {
        attributes[EmphasisAttribute.self] = values[.init(EmphasisAttribute.name)] as? Int
        attributes[SystemForegroundAttribute.self] = values[.init(SystemForegroundAttribute.name)] as? Bool
        attributes[SourceForegroundAttribute.self] = values[.init(SourceForegroundAttribute.name)] as? String
        attributes[SourceBackgroundAttribute.self] = values[.init(SourceBackgroundAttribute.name)] as? String
        attributes[CellAlignmentAttribute.self] = values[.init(CellAlignmentAttribute.name)] as? String
        attributes[ListMarkerAttribute.self] = values[.init(ListMarkerAttribute.name)] as? String
    }

    private static func emphasisColor(_ id: Int) -> NoteNativeColor? {
        switch id {
        case 1: .systemPurple
        case 2: .systemPink
        case 3: .systemOrange
        case 4: .systemMint
        case 5: .systemBlue
        default: nil
        }
    }
    private static func emphasisBackground(_ id: Int) -> Color? {
        guard let base = emphasisColor(id) else { return nil }
        #if os(macOS)
        let dynamic = NSColor(name: NSColor.Name("NotrailEmphasis-\(id)")) { appearance in
            var result = NSColor.clear
            appearance.performAsCurrentDrawingAppearance {
                if let rgb = base.usingColorSpace(.sRGB) {
                    result = NSColor(srgbRed: rgb.redComponent * 0.85, green: rgb.greenComponent * 0.85,
                                     blue: rgb.blueComponent * 0.85, alpha: 0.15)
                }
            }
            return result
        }
        return Color(dynamic)
        #else
        let dynamic = UIColor { traits in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            base.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return UIColor(red: r * 0.85, green: g * 0.85, blue: b * 0.85, alpha: 0.15)
        }
        return Color(dynamic)
        #endif
    }

    static func pointSize(in attributes: AttributeContainer) -> Double? { Typeface.from(attributes).pointSize }
    static func fontFamily(in attributes: AttributeContainer) -> String? { Typeface.from(attributes).family }
    static func setFont(pointSize: Double?, family: String? = nil, bold: Bool = false, italic: Bool = false,
                        monospaced: Bool = false, in attributes: inout AttributeContainer) {
        var type = Typeface.from(attributes)
        type.pointSize = pointSize
        type.family = family.flatMap(safeFontFamily)
        type.bold = bold; type.italic = italic; type.code = monospaced
        type.apply(to: &attributes)
    }

    static func hasStyle(_ style: NoteInlineStyle, in attributes: AttributeContainer) -> Bool {
        switch style {
        case .bold: Typeface.from(attributes).bold || fontTraits(in: attributes).bold
        case .italic: Typeface.from(attributes).italic || fontTraits(in: attributes).italic
        case .underline: attributes.underlineStyle != nil
        case .strikethrough: attributes.strikethroughStyle != nil
        case .monospaced: Typeface.from(attributes).code || fontTraits(in: attributes).monospaced
        }
    }

    private static func fontTraits(in attributes: AttributeContainer) -> (bold: Bool, italic: Bool, monospaced: Bool) {
        guard let family = Typeface.from(attributes).family,
              let font = NoteNativeFont(name: family, size: 13) else { return (false, false, false) }
        let traits = font.fontDescriptor.symbolicTraits
        #if os(macOS)
        return (traits.contains(.bold), traits.contains(.italic), traits.contains(.monoSpace))
        #else
        return (traits.contains(.traitBold), traits.contains(.traitItalic), traits.contains(.traitMonoSpace))
        #endif
    }

    /// An explicit paragraph style chooses its own font role; imported exact
    /// fonts remain intact during ordinary edits and inline formatting.
    static func resetSourceFont(in text: inout AttributedString) {
        guard !text.characters.isEmpty else { return }
        var selection = AttributedTextSelection(range: text.startIndex..<text.endIndex)
        transform(&text, selection: &selection) { attributes in
            var type = Typeface.from(attributes)
            type.pointSize = nil
            type.family = nil
            type.size = .regular
            type.apply(to: &attributes)
        }
    }

    static func setStyle(_ style: NoteInlineStyle, enabled: Bool, in attributes: inout AttributeContainer) {
        switch style {
        case .bold, .italic, .monospaced:
            var type = Typeface.from(attributes)
            if !enabled, let family = type.family, let font = NoteNativeFont(name: family, size: 13),
               style != .monospaced || fontTraits(in: attributes).monospaced {
                #if os(macOS)
                let trait: NSFontTraitMask = style == .bold ? .boldFontMask : style == .italic ? .italicFontMask : .fixedPitchFontMask
                type.family = style == .monospaced ? nil : NSFontManager.shared.convert(font, toNotHaveTrait: trait).fontName
                #else
                var traits = font.fontDescriptor.symbolicTraits
                traits.remove(style == .bold ? .traitBold : style == .italic ? .traitItalic : .traitMonoSpace)
                type.family = style == .monospaced ? nil : font.fontDescriptor.withSymbolicTraits(traits)
                    .map { UIFont(descriptor: $0, size: font.pointSize).fontName }
                #endif
            }
            switch style {
            case .bold: type.bold = enabled
            case .italic: type.italic = enabled
            default: type.code = enabled
            }
            type.apply(to: &attributes)
        case .underline: attributes.underlineStyle = enabled ? .single : nil
        case .strikethrough: attributes.strikethroughStyle = enabled ? .single : nil
        }
    }

    /// Transform each selected run separately so mixed links, image references
    /// and inline styles are not replaced by the selection's common attributes.
    static func transform(_ text: inout AttributedString, selection: inout AttributedTextSelection,
                          attributes update: (inout AttributeContainer) -> Void) {
        let ranges: [NSRange]
        switch selection.indices(in: text) {
        case .insertionPoint:
            text.transformAttributes(in: &selection, body: update)
            return
        case .ranges(let selected): ranges = selected.ranges.map { NSRange($0, in: text) }
        }
        let runs = text.runs.map { (NSRange($0.range, in: text), $0.attributes) }
        for (run, original) in runs {
            for selected in ranges {
                let intersection = NSIntersectionRange(run, selected)
                guard intersection.length > 0,
                      let bounds = Range(intersection, in: String(text.characters)),
                      let lower = AttributedString.Index(bounds.lowerBound, within: text),
                      let upper = AttributedString.Index(bounds.upperBound, within: text) else { continue }
                var attributes = original
                update(&attributes)
                text[lower..<upper].setAttributes(attributes)
            }
        }
        var restored = RangeSet<AttributedString.Index>()
        for range in ranges {
            guard let bounds = Range(range, in: String(text.characters)),
                  let lower = AttributedString.Index(bounds.lowerBound, within: text),
                  let upper = AttributedString.Index(bounds.upperBound, within: text) else { continue }
            restored.insert(contentsOf: lower..<upper)
        }
        selection = AttributedTextSelection(ranges: restored)
    }

    static func size(in attributes: AttributeContainer) -> NoteTextSize {
        Typeface.from(attributes).size
    }

    static func setSize(_ size: Double, in attributes: inout AttributeContainer) {
        var type = Typeface.from(attributes)
        type.pointSize = size
        type.apply(to: &attributes)
    }

    static func render(_ markdown: String, forEditing: Bool = false, sourcePositions: Bool = false) -> AttributedString {
        let parsed = (try? AttributedString(
            markdown: markdown,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, appliesSourcePositionAttributes: sourcePositions)
        )) ?? AttributedString(markdown)
        guard forEditing || markdown.contains("<") else { return parsed }
        var output = AttributedString()
        var stack: [HTMLStyle] = []
        for run in parsed.runs {
            let part = AttributedString(parsed[run.range])
            let text = String(part.characters)
            if run.inlinePresentationIntent?.contains(.inlineHTML) == true {
                let tags = text.matches(of: tagPattern).map { String($0.output) }
                if !tags.isEmpty, tags.joined() == text {
                    for tag in tags {
                        if tag.range(of: #"^<br\s*/?>$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                            let newline = AttributedString("\n", attributes: run.attributes)
                            output.append(applyingHTMLStyles(to: newline, intent: run.inlinePresentationIntent,
                                                             stack: stack, forEditing: forEditing))
                            continue
                        }
                        guard let parsedTag = htmlTag(tag) else { return parsed }
                        if parsedTag.closing {
                            guard stack.last?.name == parsedTag.style.name else { return parsed }
                            stack.removeLast()
                        } else { stack.append(parsedTag.style) }
                    }
                    continue
                }
            }
            output.append(applyingHTMLStyles(to: part, intent: run.inlinePresentationIntent, stack: stack, forEditing: forEditing))
        }
        return stack.isEmpty ? output : parsed
    }

    private static func applyingHTMLStyles(to original: AttributedString, intent initialIntent: InlinePresentationIntent?,
                                           stack: [HTMLStyle], forEditing: Bool) -> AttributedString {
        var part = original
        var intent = initialIntent ?? []
        intent.remove(.inlineHTML)
        if stack.contains(where: \.bold) { intent.insert(.stronglyEmphasized) }
        if stack.contains(where: \.italic) { intent.insert(.emphasized) }
        if stack.contains(where: \.strike) { intent.insert(.strikethrough) }
        if stack.contains(where: \.code) { intent.insert(.code) }
        part.inlinePresentationIntent = forEditing || intent.isEmpty ? nil : intent
        if stack.contains(where: \.underline) { part.underlineStyle = .single }
        if intent.contains(.strikethrough) { part.strikethroughStyle = .single }
        if let link = stack.compactMap(\.link).last { part.link = link }
        if let marker = stack.compactMap(\.listMarker).last { part[ListMarkerAttribute.self] = marker }
        if let alignment = stack.compactMap(\.alignment).last { part[CellAlignmentAttribute.self] = alignment }
        let sourceForeground = stack.compactMap(\.foreground).last
        let sourceBackground = stack.compactMap(\.background).last
        if let color = sourceForeground { part.foregroundColor = Self.color(fromCSS: color) }
        if let color = sourceBackground { part.backgroundColor = Self.color(fromCSS: color) }
        if let emphasis = stack.compactMap(\.emphasis).last {
            part[EmphasisAttribute.self] = emphasis
            part[SourceForegroundAttribute.self] = sourceForeground
            part[SourceBackgroundAttribute.self] = sourceBackground
            part.backgroundColor = emphasisBackground(emphasis) ?? part.backgroundColor
            if stack.compactMap(\.systemForeground).last == true, let system = emphasisColor(emphasis) {
                part[SystemForegroundAttribute.self] = true
                part.foregroundColor = Color(system)
            }
        }
        let pointSize = stack.compactMap(\.pointSize).last
        let family = stack.compactMap(\.family).last
        if pointSize != nil || family != nil || (forEditing && !intent.isDisjoint(with: [.stronglyEmphasized, .emphasized, .code])) {
            var attributes = part.runs.first?.attributes ?? AttributeContainer()
            Typeface(pointSize: pointSize, family: family, bold: intent.contains(.stronglyEmphasized),
                 italic: intent.contains(.emphasized), code: intent.contains(.code)).apply(to: &attributes)
            part.setAttributes(attributes)
        }
        return part
    }

    /// A self-addressed URL is detected again after a text edit. Keeping its
    /// old destination while inserting characters would freeze a partial host.
    /// Named links retain their explicit destinations.
    static func editingAddressText(_ text: AttributedString) -> AttributedString {
        var result = text
        for (url, range) in text.runs[\.link] {
            if let url, standaloneAddress(String(text[range].characters)) == url {
                result[range].link = nil
            }
        }
        return result
    }

    private static func linkingWebAddresses(in text: AttributedString) -> AttributedString {
        let plain = String(text.characters)
        guard plain.localizedCaseInsensitiveContains("://") || plain.localizedCaseInsensitiveContains("www."),
              let linkDetector else { return text }
        var result = text
        for match in linkDetector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard let url = match.url, isWebURL(url), let bounds = Range(match.range, in: plain),
                  let lower = AttributedString.Index(bounds.lowerBound, within: text),
                  let upper = AttributedString.Index(bounds.upperBound, within: text) else { continue }
            let label = plain[bounds].lowercased()
            guard label.hasPrefix("https://") || label.hasPrefix("http://") || label.hasPrefix("www.") else { continue }
            let range = lower..<upper
            // Detect across style boundaries without replacing named links,
            // image destinations, or literal code.
            guard !text[range].runs.contains(where: {
                $0.link != nil || $0.imageURL != nil || Typeface.from($0.attributes).code
            }) else { continue }
            result[range].link = url
        }
        return result
    }

    static func markdown(_ attributed: AttributedString, preservingLineBreakStyles: Bool = false) -> String {
        let linked = linkingWebAddresses(in: attributed)
        return linked.runs.map { run in
            let text = String(linked[run.range].characters)
            let type = Typeface.from(run.attributes)
            let segments = preservingLineBreakStyles ? [text] : text.components(separatedBy: "\n")
            return segments.map { line in
                guard !line.isEmpty else { return line }
                var value: String
                let codeNeedsHTML = preservingLineBreakStyles || line.contains { $0 == "\r" || $0 == "\u{2028}" || $0 == "\u{2029}" }
                if type.code && !codeNeedsHTML {
                    let fence = String(repeating: "`", count: line.filter { $0 == "`" }.count + 1)
                    // CommonMark strips one padding space only when the code
                    // contains a non-space character. All-space code is literal.
                    let padding = line.allSatisfy { $0 == " " } ? "" : " "
                    value = fence + padding + line + padding + fence
                } else { value = run.link == nil && run.imageURL == nil ? markdownWithWebLinks(line) : escaped(line) }
                if preservingLineBreakStyles {
                    value = value.replacingOccurrences(of: "\n", with: "<br>")
                }
                if type.code && codeNeedsHTML { value = "<code>\(value)</code>" }
                if let url = run.imageURL { value = "![\(value)](<\(url.absoluteString)>)" }
                else if let url = run.link { value = linkMarkdown(value, to: url) }
                if type.bold { value = "<strong>\(value)</strong>" }
                if type.italic { value = "<em>\(value)</em>" }
                if run.underlineStyle != nil { value = "<u>\(value)</u>" }
                if run.strikethroughStyle != nil { value = "<del>\(value)</del>" }
                var declarations: [String] = []
                if let marker = run[ListMarkerAttribute.self] { declarations.append("--apple-notes-list-marker:\(marker)") }
                if let emphasis = run[EmphasisAttribute.self] { declarations.append("--apple-notes-emphasis:\(emphasis)") }
                if run[SystemForegroundAttribute.self] == true { declarations.append("--apple-notes-emphasis-system-foreground:1") }
                if let alignment = run[CellAlignmentAttribute.self] { declarations.append("text-align:\(alignment)") }
                if let size = type.pointSize { declarations.append("font-size:\(number(size))px") }
                else if type.size != .regular { declarations.append("font-size:\(type.size.rawValue)px") }
                if let family = type.family { declarations.append("font-family:\(family)") }
                let foreground = run[SourceForegroundAttribute.self] ?? cssColor(run.foregroundColor)
                if let color = foreground { declarations.append("color:\(color)") }
                if !declarations.isEmpty { value = "<span style=\"\(declarations.joined(separator: ";"))\">\(value)</span>" }
                let background = run[SourceBackgroundAttribute.self] ?? cssColor(run.backgroundColor)
                if let color = background { value = "<mark style=\"background-color:\(color)\">\(value)</mark>" }
                return value
            }.joined(separator: "\n")
        }.joined()
    }

    private static func number(_ value: Double) -> String { value.rounded() == value ? String(Int(value)) : String(value) }

    static func previewURLs(in text: [AttributedString]) -> [URL] {
        var seen = Set<URL>()
        return text.flatMap { text in
            text.runs.compactMap { run in
                guard let url = run.link, isWebURL(url), run.imageURL == nil,
                      url.user == nil, url.password == nil, seen.insert(url).inserted else { return nil }
                return url
            }
        }
    }

    static func standaloneAddress(_ text: String) -> URL? {
        let label = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = label.lowercased()
        guard !label.contains(where: \.isWhitespace),
              lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://") || lowercased.hasPrefix("www."),
              let match = linkDetector?.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)),
              match.range.length == label.utf16.count, let url = match.url, isWebURL(url),
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func markdownWithWebLinks(_ line: String) -> String {
        guard line.localizedCaseInsensitiveContains("://") || line.localizedCaseInsensitiveContains("www."),
              let linkDetector else { return escaped(line) }
        var result = ""
        var start = line.startIndex
        for match in linkDetector.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            guard let url = match.url, isWebURL(url), let range = Range(match.range, in: line) else { continue }
            let address = line[range]
            let lowercased = address.lowercased()
            guard lowercased.hasPrefix("https://") || lowercased.hasPrefix("http://") || lowercased.hasPrefix("www.")
            else { continue }
            result += escaped(String(line[start..<range.lowerBound]))
            let label = escaped(String(address))
            result += linkMarkdown(label, to: url)
            start = range.upperBound
        }
        return result + escaped(String(line[start...]))
    }

    private static func isWebURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return (scheme == "https" || scheme == "http") && url.host?.isEmpty == false
    }

    private static func linkMarkdown(_ label: String, to url: URL) -> String {
        let destination = url.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
        return "[\(label)](<\(destination)>)"
    }

    static func escaped(_ value: String) -> String {
        let markers = Set("\\`*_[]<>~")
        var result = value.reduce(into: "") { result, character in
            switch character {
            case "&": result.append("&amp;")
            case ":": result.append("&#58;")
            case "\r\n": result.append("&#13;\n")
            case "\r": result.append("&#13;")
            case "\u{2028}": result.append("&#8232;")
            case "\u{2029}": result.append("&#8233;")
            default:
                if markers.contains(character) { result.append("\\") }
                result.append(character)
            }
        }
        if let expression = try? NSRegularExpression(pattern: #"^([ \t]*)(#{1,6}|[-+]|[0-9]+[.)])(?=\s|$)"#),
           let match = expression.firstMatch(in: result, range: NSRange(location: 0, length: result.utf16.count)),
           let range = Range(match.range(at: 2), in: result) {
            let marker = String(result[range])
            if marker.first?.isNumber == true { result.replaceSubrange(range, with: String(marker.dropLast()) + "\\" + marker.suffix(1)) }
            else { result.insert("\\", at: range.lowerBound) }
        }
        return result
    }
}
