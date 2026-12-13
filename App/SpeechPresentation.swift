import NotesCore
import SwiftUI

struct SpeechPresentation: View {
    @Environment(LibraryModel.self) private var library

    let noteID: UUID
    let onClose: () -> Void

    static func canOpen(_ note: Note) -> Bool {
        note.sealed == nil && note.board == nil && note.trashedAt == nil &&
            MarkdownFrontMatter.body(in: note.body).contains(where: { !$0.isWhitespace })
    }

    static func readableNote(_ id: UUID, in library: LibraryModel) -> Note? {
        guard let note = library.editableNote(id), canOpen(note) else { return nil }
        return note
    }

    var body: some View {
        if let note = Self.readableNote(noteID, in: library) {
            let blocks = MarkdownBlock.parse(note.body)
            let referenced = Set(blocks.flatMap { block -> [UUID] in
                guard block.kind == .paragraph else { return [] }
                return block.text.components(separatedBy: "\n").compactMap(SpeechBlockContent.illustrationID)
            })
            let attachments = note.attachments.filter(\.isImage)
            let trailing = attachments.filter { $0.isInline != true && !referenced.contains($0.id) }
            SpeechPresentationReader(blocks: blocks, drawings: note.drawings ?? [], attachments: attachments,
                                     trailingImages: trailing, onClose: onClose)
                .id(note.id)
        } else {
            Color.clear.task { onClose() }
        }
    }
}

private struct SpeechPresentationReader: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LibraryModel.self) private var library
    @AppStorage("speechPresentationTextSizeOffset") private var textSizeOffset = 0
    @AppStorage("speechPresentationBlockSpacing") private var blockSpacing = 18
    @AppStorage("speechPresentationScrollSpeed") private var scrollSpeed = 3
    @State private var activeRow: Row?
    @State private var introProgress: CGFloat = 0
    @State private var textHeight: CGFloat?
    @State private var appearanceShown = false
    @State private var appearanceButtonFrame = CGRect.zero
    @State private var autoScrollEnabled = false
    @State private var autoScrollPaused = false
    @State private var autoScrollFeedback: AutoScrollFeedback?
    @State private var illustrationStore = NoteInlineImageStore()
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var textSizeScale: CGFloat = 1
    @State private var idleTimerSession = UUID()
    private let baseTextSize: CGFloat = 20
    private let columnWidth: CGFloat = .infinity
    #else
    private let textSizeScale: CGFloat = 1
    private let baseTextSize = NSFont.preferredFont(forTextStyle: .body).pointSize + 3
    private let columnWidth: CGFloat = 1_100
    #endif

    let blocks: [MarkdownBlock]
    let drawings: [NoteDrawing]
    let attachments: [Attachment]
    let trailingImages: [Attachment]
    let onClose: () -> Void

    private enum AutoScrollFeedback: String {
        case paused = "pause.fill"
        case resumed = "play.fill"
    }

    private enum Row: Equatable {
        case paragraph(Int), drawing(UUID), image(UUID)

        var accessibilityID: String {
            switch self {
            case .paragraph(let id): "speech-paragraph-\(id)"
            case .drawing(let id): "speech-drawing-\(id)"
            case .image(let id): "speech-image-\(id)"
            }
        }
    }

    private let leadingGutter: CGFloat = 40
    private let textTopInset: CGFloat = 18
    private let controlHorizontalInset: CGFloat = 12
    private let controlVerticalInset: CGFloat = 10
    private let controlTargetSize: CGFloat = 44
    private let panelSpacing: CGFloat = 4
    private let coordinateSpace = "speech-presentation-scroll"
    private var textSize: CGFloat { (baseTextSize + CGFloat(textSizeOffset)) * textSizeScale }
    private static let defaultSwatch = Color(red: 0.45, green: 0.56, blue: 0.43)
    private var highlightChoice: String? { library.appearance.speechHighlight }
    private var highlightTint: Color? { highlightChoice.flatMap(Palette.color) }
    private var highlightPresets: [(String, LocalizedStringKey)] {
        [("default", "Default")] + Palette.presets.filter { ["blue", "violet", "orange", "red"].contains($0.0) }
    }

    private var pageColor: Color {
        colorScheme == .dark ? Color(red: 0.09, green: 0.10, blue: 0.09)
            : Color(red: 0.985, green: 0.981, blue: 0.965)
    }

    private var activeInk: Color {
        if let highlightTint {
            let base: Color = colorScheme == .dark ? .white : .black
            return base.mix(with: highlightTint, by: 0.40)
        }
        return colorScheme == .dark ? Color(red: 0.79, green: 0.88, blue: 0.79)
            : Color(red: 0.19, green: 0.30, blue: 0.22)
    }

    private var activeBackground: Color {
        if let highlightTint {
            if colorScheme == .dark {
                return Color(white: 0.25).mix(with: highlightTint, by: 0.22)
            }
            return Color(white: 0.94).mix(with: highlightTint, by: 0.16, in: .device)
        }
        return colorScheme == .dark ? Color(red: 0.15, green: 0.21, blue: 0.16)
            : Color(red: 0.91, green: 0.935, blue: 0.89)
    }

    var body: some View {
        GeometryReader { screen in
            let safeArea = screen.safeAreaInsets
            let fullHeight = screen.size.height + safeArea.top + safeArea.bottom
            let fixedLine = max(24, fullHeight / 3 - safeArea.top)
            readingArea(fixedLine: fixedLine, viewport: screen.size)
                .overlay { autoScrollIndicator }
                .overlay {
                    if appearanceShown {
                        NoteEditorPanelDismissal { appearanceShown = false }
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    ZStack(alignment: .bottomLeading) {
                        if appearanceShown {
                            appearancePanel(in: screen.size)
                                .transition(NoteMenuExpansion(source: appearanceButtonFrame.insetBy(dx: 5, dy: 5)))
                        }
                    }
                    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.85), value: appearanceShown)
                    .padding(.leading, controlHorizontalInset)
                    .padding(.bottom, controlVerticalInset + controlTargetSize + panelSpacing)
                }
                .overlay(alignment: .bottomLeading) {
                    appearanceButton
                        .padding(.leading, controlHorizontalInset)
                        .padding(.bottom, controlVerticalInset)
                }
                .overlay(alignment: .topTrailing) {
                    closeButton
                        .padding(.trailing, controlHorizontalInset)
                        .padding(.top, controlVerticalInset)
                }
        }
        .background(pageColor.ignoresSafeArea())
        .onChange(of: autoScrollEnabled) {
            autoScrollPaused = false
            autoScrollFeedback = nil
        }
        .task(id: autoScrollFeedback) {
            guard autoScrollFeedback != nil else { return }
            do { try await Task.sleep(for: .milliseconds(850)) }
            catch { return }
            guard !Task.isCancelled else { return }
            autoScrollFeedback = nil
        }
        .task(id: NoteInlineImageStore.key(attachments, includingTrailingImages: true)) {
            await illustrationStore.load(attachments, disk: library.disk, includingTrailingImages: true)
        }
        .onDisappear { illustrationStore.reset() }
        #if os(iOS)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { SpeechIdleTimer.acquire(idleTimerSession) }
        .onDisappear { SpeechIdleTimer.release(idleTimerSession) }
        #endif
    }

    private func readingArea(fixedLine: CGFloat, viewport: CGSize) -> some View {
        let firstLine = min(fixedLine, textTopInset + CGFloat(blockSpacing) / 2 + textSize * 0.55)
        let lastLine = textHeight.map { textTopInset + $0 - 1 } ?? fixedLine
        let travel = max(0, min(fixedLine, lastLine) - firstLine)
        let advance = min(introProgress, travel)
        let readingLine = firstLine + advance

        return ZStack(alignment: .top) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(blocks) { block in
                        readingRow(.paragraph(block.id), readingLine: readingLine) { ink in
                            SpeechBlockContent(block: block, textSize: textSize, ink: ink,
                                               images: illustrationStore.images, attachments: attachments)
                        }
                    }
                    ForEach(drawings) { drawing in
                        readingRow(.drawing(drawing.id), readingLine: readingLine) { _ in
                            NoteDrawingSurface(image: nil, marks: drawing.marks, isInline: true)
                                .aspectRatio(CGFloat(drawing.aspectRatio ?? 1), contentMode: .fit)
                                .accessibilityLabel("Drawing Attachment")
                        }
                    }
                    ForEach(trailingImages) { attachment in
                        readingRow(.image(attachment.id), readingLine: readingLine) { _ in
                            SpeechIllustration(attachment: attachment, image: illustrationStore.images[attachment.id])
                        }
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { textHeight = $0 }
                .padding(.leading, leadingGutter)
                .padding(.trailing, 26)
                .padding(.top, textTopInset)
                .padding(.bottom, 22)
                .frame(maxWidth: columnWidth)
                .frame(maxWidth: .infinity, minHeight: viewport.height, alignment: .top)
                // Reserve scroll distance for the guide while holding the text still during the introduction.
                .offset(y: advance - travel)
                .padding(.top, travel)
            }
            .coordinateSpace(name: coordinateSpace)
            .modifier(SpeechAutoScroll(isEnabled: $autoScrollEnabled, isPaused: autoScrollPaused, speed: scrollSpeed) { offset in
                let progress = min(travel, offset)
                if introProgress != progress { introProgress = progress }
            })
            .contentShape(.rect)
            .simultaneousGesture(
                SpatialTapGesture().onEnded { tap in
                    let center = CGRect(origin: .zero, size: viewport)
                        .insetBy(dx: viewport.width * 0.10, dy: viewport.height * 0.20)
                    if center.contains(tap.location) { toggleAutoScrollPause() }
                },
                isEnabled: autoScrollEnabled && !appearanceShown
            )
            .accessibilityIdentifier("speech-presentation-scroll")
            .accessibilityActions {
                if autoScrollEnabled && !appearanceShown {
                    Button(action: toggleAutoScrollPause) {
                        Text(autoScrollPaused ? "Resume Auto-Scroll" : "Pause Auto-Scroll")
                    }
                }
            }

            if activeRow != nil {
                Image(systemName: "arrowtriangle.right.fill")
                    .flipsForRightToLeftLayoutDirection(true)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(activeInk)
                    .frame(height: 16)
                    .padding(.leading, leadingGutter - 16)
                    .frame(maxWidth: columnWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .offset(y: readingLine - 8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func toggleAutoScrollPause() {
        guard autoScrollEnabled, !appearanceShown else { return }
        autoScrollPaused.toggle()
        autoScrollFeedback = autoScrollPaused ? .paused : .resumed
    }

    private var autoScrollIndicator: some View {
        ZStack {
            if let autoScrollFeedback {
                Image(systemName: autoScrollFeedback.rawValue)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.42))
                    .contentTransition(.opacity)
                    .frame(width: 52, height: 52)
                    .background(pageColor.opacity(0.88), in: .rect(cornerRadius: AppLayout.cornerRadius))
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: autoScrollFeedback)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var closeButton: some View {
        Button(action: onClose) {
            readerControl("xmark", size: 14, color: .primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("close-speech-presentation")
    }

    private var appearanceButton: some View {
        Button {
            appearanceShown.toggle()
        } label: {
            readerControl("textformat", size: 16, color: appearanceShown ? activeInk : .primary)
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { appearanceButtonFrame = $0 }
        .accessibilityLabel("Speech Appearance Settings")
        .accessibilityAddTraits(appearanceShown ? .isSelected : [])
        .accessibilityIdentifier("speech-appearance-button")
    }

    private func readerControl(_ symbol: String, size: CGFloat, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 34, height: 34)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: AppLayout.cornerRadius))
            .frame(width: controlTargetSize, height: controlTargetSize)
            .contentShape(.rect)
    }

    private func appearancePanel(in viewport: CGSize) -> some View {
        NoteEditorPanel(width: min(300, viewport.width - 2 * controlHorizontalInset),
                        height: NoteEditorPanelMetrics.maximumHeight(in: viewport, toolbarHeight: controlTargetSize,
                                                                    spacing: panelSpacing, bottomInset: controlVerticalInset),
                        id: "speech-appearance-panel", usesGlass: true) {
            VStack(spacing: 8) {
                appearanceRow("Text Size", id: "speech-text-size", value: Int(textSize.rounded()),
                              setting: $textSizeOffset, limits: -4...12, step: 1)
                appearanceRow("Block Spacing", id: "speech-block-spacing", value: blockSpacing,
                              setting: $blockSpacing, limits: 6...42, step: 4)
                Divider()
                highlightPicker
                Divider()
                HStack {
                    Text("Auto-Scroll")
                        .font(.callout)
                        .accessibilityHidden(true)
                    Spacer()
                    Toggle("Auto-Scroll", isOn: $autoScrollEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("speech-auto-scroll")
                }
                .frame(minHeight: 36)
                appearanceRow("Scroll Speed", id: "speech-scroll-speed", value: scrollSpeed,
                              setting: $scrollSpeed, limits: 1...8, step: 1)
            }
            .padding(10)
        }
    }

    private var highlightPicker: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Highlight Color")
                .font(.callout)
            HStack(spacing: 0) {
                ForEach(highlightPresets, id: \.0) { choice, title in
                    let selected = choice == (highlightChoice ?? "default")
                    Button {
                        setHighlight(choice == "default" ? nil : choice)
                    } label: {
                        let shape = RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                        shape.fill(Palette.color(choice) ?? Self.defaultSwatch)
                            .overlay { shape.strokeBorder(.primary.opacity(0.25)) }
                            .frame(width: 24, height: 24)
                            .overlay {
                                if selected { shape.strokeBorder(.primary, lineWidth: 2).padding(-4) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("speech-highlight-\(choice)")
                }
                ColorPicker("Custom Color", selection: Binding(
                    get: { highlightTint ?? Self.defaultSwatch },
                    set: { setHighlight(Palette.hex($0)) }
                ), supportsOpacity: false)
                .labelsHidden()
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("speech-highlight-custom")
            }
        }
    }

    private func setHighlight(_ choice: String?) {
        guard choice != highlightChoice else { return }
        library.updateAppearance { $0.speechHighlight = choice }
    }

    private func appearanceRow(_ title: LocalizedStringKey, id: String, value: Int,
                               setting: Binding<Int>, limits: ClosedRange<Int>, step: Int) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                adjustmentButton("Decrease", symbol: "minus", id: "\(id)-decrease",
                                 enabled: limits.contains(setting.wrappedValue - step)) {
                    setting.wrappedValue -= step
                }
                Text(value, format: .number)
                    .font(.callout.monospacedDigit())
                    .frame(minWidth: 28)
                    .accessibilityIdentifier("\(id)-value")
                adjustmentButton("Increase", symbol: "plus", id: "\(id)-increase",
                                 enabled: limits.contains(setting.wrappedValue + step)) {
                    setting.wrappedValue += step
                }
            }
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: AppLayout.cornerRadius))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func adjustmentButton(_ title: LocalizedStringKey, symbol: String, id: String,
                                  enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    private func readingRow<Content: View>(_ row: Row, readingLine: CGFloat,
                                           @ViewBuilder content: (Color) -> Content) -> some View {
        let active = activeRow == row
        return content(active ? activeInk : Color.primary.opacity(0.9))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, CGFloat(blockSpacing) / 2)
            .background(active ? activeBackground : Color.clear, in: .rect(cornerRadius: AppLayout.cornerRadius))
            .accessibilityIdentifier(row.accessibilityID)
            .accessibilityAddTraits(active ? .isSelected : [])
            .onGeometryChange(for: Bool.self) { proxy in
                let frame = proxy.frame(in: .named(coordinateSpace))
                return frame.minY <= readingLine && readingLine < frame.maxY
            } action: { intersects in
                if intersects {
                    activeRow = row
                } else if activeRow == row {
                    activeRow = nil
                }
            }
            .onDisappear {
                if activeRow == row { activeRow = nil }
            }
    }
}

#if os(iOS)
@MainActor
private enum SpeechIdleTimer {
    private static var sessions: Set<UUID> = []
    private static var priorState = false

    static func acquire(_ session: UUID) {
        if sessions.isEmpty { priorState = UIApplication.shared.isIdleTimerDisabled }
        sessions.insert(session)
        UIApplication.shared.isIdleTimerDisabled = true
    }

    static func release(_ session: UUID) {
        guard sessions.remove(session) != nil, sessions.isEmpty else { return }
        UIApplication.shared.isIdleTimerDisabled = priorState
    }
}
#endif

#if os(macOS)
@MainActor
final class MacSpeechPresentation: NSWindowController, NSWindowDelegate {
    private let onClose: () -> Void

    init(title: String, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let bounds = screen?.visibleFrame.insetBy(dx: 70, dy: 55) ?? NSRect(x: 0, y: 0, width: 850, height: 650)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false, screen: screen)
        window.isReleasedWhenClosed = false
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.collectionBehavior = .fullScreenPrimary
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func present(_ content: some View) {
        guard let window else { return }
        window.contentView = NSHostingView(rootView: content)
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}
#endif
