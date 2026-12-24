import ImageIO
import NotesCore
import SwiftUI
import UniformTypeIdentifiers

extension Attachment {
    var isImage: Bool {
        UTType(type)?.conforms(to: .image) == true
            || UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true
    }
}

struct NoteDrawingEdit: Identifiable {
    enum Target {
        case sketch
        case image(Attachment, URL)
    }

    let target: Target
    let drawing: NoteDrawing
    var id: UUID { drawing.id }

    init(sketch: NoteDrawing = NoteDrawing()) {
        target = .sketch
        drawing = sketch
    }

    init(attachment: Attachment, url: URL) {
        target = .image(attachment, url)
        drawing = attachment.markup ?? NoteDrawing()
    }
}

enum NoteDrawingImage {
    static func load(_ url: URL, maxSize: Int) async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSize
            ] as CFDictionary)
        }.value
    }
}

struct NoteDrawingSurface: View {
    let image: CGImage?
    let marks: [NoteDrawing.Mark]
    var isSketch = false
    var isInline = false

    static let sketchRatio: CGFloat = 1

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
            } else {
                if !isInline {
                    Color.white
                    if isSketch { dotGrid }
                }
            }
            Canvas { context, size in
                let hasErasures = marks.contains { $0.erasure != nil }
                if hasErasures {
                    context.drawLayer { fills in drawFills(in: fills, size: size) }
                } else {
                    drawFills(in: context, size: size)
                }
                if hasErasures || marks.contains(where: { $0.fillColor != nil }) {
                    context.drawLayer { ink in drawStrokes(in: ink, size: size) }
                } else {
                    drawStrokes(in: context, size: size)
                }
            }
        }
        .clipped()
    }

    private func drawFills(in context: GraphicsContext, size: CGSize) {
        for mark in marks {
            if mark.erasure != nil {
                erase(mark, in: context, size: size)
            } else if let region = mark.fillRegion {
                context.withCGContext { quartz in
                    quartz.saveGState()
                    defer { quartz.restoreGState() }
                    quartz.translateBy(x: 0, y: size.height)
                    quartz.scaleBy(x: 1, y: -1)
                    region.paint(in: quartz, bounds: CGRect(origin: .zero, size: size), rgb: mark.color)
                }
            } else if let fill = mark.fillColor {
                context.fill(mark.path(in: size, lineWidth: mark.lineWidth(in: size)),
                             with: .color(Color(drawingRGB: fill)))
            }
        }
    }

    private func erase(_ mark: NoteDrawing.Mark, in context: GraphicsContext, size: CGSize) {
        var eraser = context
        eraser.blendMode = .destinationOut
        eraser.fill(mark.eraserFootprint(in: size), with: .color(.white))
    }

    private func drawStrokes(in context: GraphicsContext, size: CGSize) {
        for mark in marks where mark.fillRegion == nil {
            if mark.erasure != nil {
                erase(mark, in: context, size: size)
                continue
            }
            let width = mark.lineWidth(in: size)
            let path = mark.path(in: size, lineWidth: width)
            if mark.fillColor != nil {
                // Preserve the original stacking of drawings with filled vector shapes.
                var cover = context
                cover.blendMode = .destinationOut
                cover.fill(path, with: .color(.white))
            }
            let color = isInline && mark.color == 0x202124 ? Color.primary : Color(drawingRGB: mark.color)
            context.stroke(path, with: .color(color.opacity(mark.tool == .marker ? 0.38 : 1)),
                           style: mark.strokeStyle(width))
        }
    }

    private var dotGrid: some View {
        Canvas { context, size in
            var dots = Path()
            for x in stride(from: 12.0, to: size.width, by: 16) {
                for y in stride(from: 12.0, to: size.height, by: 16) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
                }
            }
            context.fill(dots, with: .color(.black.opacity(0.12)))
        }
    }
}

struct NoteDrawingCard: View {
    let attachment: Attachment
    let url: URL
    var session: NoteDrawingSession?
    let perform: (NoteAttachmentAction) -> Void
    private var filename: String { attachment.name }
    private var drawing: NoteDrawing? { attachment.markup }
    @State private var image: CGImage?
    @State private var imageFailed = false

    var body: some View {
        Group {
            if let session {
                if let image = session.image ?? image {
                    NoteDrawingCanvas(session: session, image: image, isSketch: false)
                        .aspectRatio(CGFloat(image.width) / CGFloat(image.height), contentMode: .fit)
                        .frame(maxWidth: .infinity)
                } else if imageFailed {
                    ContentUnavailableView("Couldn't open the image", systemImage: "photo.badge.exclamationmark")
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 180)
                }
            } else {
                preview.contextMenu {
                    NoteAttachmentMenuActions(attachment: attachment, perform: perform)
                }
            }
        }
        .task(id: url) {
            // Keep the same bitmap when the preview becomes an editable canvas.
            image = await NoteDrawingImage.load(url, maxSize: 2400)
            imageFailed = image == nil
            session?.image = image
        }
        .onChange(of: session?.drawing.id, initial: true) {
            session?.image = image
        }
        .onChange(of: image.map { ObjectIdentifier($0) }) {
            session?.image = image
        }
    }

    private var preview: some View {
        Button { perform(.open) } label: {
            Group {
                if let image {
                    NoteDrawingSurface(image: image, marks: drawing?.marks ?? [])
                        .aspectRatio(CGFloat(image.width) / CGFloat(image.height), contentMode: .fit)
                        .frame(maxWidth: min(360, 240 * CGFloat(image.width) / CGFloat(image.height)))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "pencil.tip")
                                .padding(8)
                                .background(.regularMaterial, in: .circle)
                                .padding(8)
                                .accessibilityHidden(true)
                        }
                } else {
                    Label(filename, systemImage: "photo")
                        .lineLimit(1)
                        .padding(12)
                }
            }
            .background(.quaternary)
            .clipShape(.rect(cornerRadius: AppLayout.cornerRadius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: filename))
        .accessibilityIdentifier("markup-attachment")
        .accessibilityHint("Open Original")
    }
}

@Observable @MainActor
final class NoteDrawingSession {
    enum Tool: String, CaseIterable, Identifiable {
        case pen, marker, fill, eraser, line, arrow, ellipse, rectangle
        var id: Self { self }
        var symbol: String {
            switch self {
            case .pen: "pencil.tip"
            case .marker: "highlighter"
            case .fill: "paint.bucket.classic"
            case .eraser: "eraser"
            case .line: "line.diagonal"
            case .arrow: "arrow.up.right"
            case .ellipse: "circle"
            case .rectangle: "rectangle"
            }
        }
        var label: LocalizedStringKey {
            switch self {
            case .pen: "Pen"
            case .marker: "Highlight"
            case .fill: "Fill Area"
            case .eraser: "Eraser"
            case .line: "Line"
            case .arrow: "Arrow"
            case .ellipse: "Oval"
            case .rectangle: "Rectangle"
            }
        }
        var shape: Bool { self == .line || self == .arrow || self == .ellipse || self == .rectangle }
    }

    enum Ink: UInt32, CaseIterable, Identifiable {
        case black = 0x202124, white = 0xFFFFFF, red = 0xD93025, orange = 0xB45309,
             yellow = 0xE0AA00, green = 0x188038, blue = 0x1769E0
        var id: Self { self }
        var label: LocalizedStringKey {
            switch self {
            case .black: "Black"
            case .white: "White"
            case .red: "Red"
            case .orange: "Orange"
            case .yellow: "Yellow"
            case .green: "Green"
            case .blue: "Blue"
            }
        }
    }

    /// Brush diameter as a fraction of the shorter canvas dimension.
    static let widthRange = 0.0025...0.1

    let edit: NoteDrawingEdit
    var image: CGImage?
    var isImage: Bool {
        if case .image = edit.target { return true }
        return false
    }
    var drawing: NoteDrawing {
        didSet { if drawing != oldValue { onChange?(drawing) } }
    }
    private let onChange: ((NoteDrawing) -> Void)?
    var tool: Tool = .pen
    var shape: Tool = .arrow
    private var inkColors: [Tool: UInt32] = [.marker: Ink.yellow.rawValue]
    private var widths: [Tool: Double] = [.marker: 0.03, .eraser: 0.05]
    private(set) var stroke: NoteDrawing.Mark?
    var undo: [NoteDrawing.Edit] { drawing.undoHistory ?? [] }
    var redo: [NoteDrawing.Edit] { drawing.redoHistory ?? [] }

    init(edit: NoteDrawingEdit, onChange: ((NoteDrawing) -> Void)? = nil) {
        self.edit = edit
        self.onChange = onChange
        drawing = edit.drawing
    }

    var currentRGB: UInt32 {
        get { inkColors[tool] ?? Ink.black.rawValue }
        set {
            guard tool != .eraser else { return }
            inkColors[tool] = newValue & 0xFFFFFF
        }
    }

    var currentWidth: Double {
        get { widths[tool] ?? 0.01 }
        set {
            guard tool != .fill, newValue.isFinite else { return }
            widths[tool] = min(Self.widthRange.upperBound, max(Self.widthRange.lowerBound, newValue))
        }
    }

    func commit(_ marks: [NoteDrawing.Mark]) {
        guard marks != drawing.marks else { return }
        var updated = drawing
        updated.commit(marks)
        drawing = updated
    }

    func undoStroke() {
        var updated = drawing
        let changed = updated.undoStroke()
        drawing = updated
        if changed { AppHaptics.play(.lightImpact) }
    }

    func redoStroke() {
        var updated = drawing
        let changed = updated.redoStroke()
        drawing = updated
        if changed { AppHaptics.play(.lightImpact) }
    }

    func draw(from start: CGPoint, to location: CGPoint, size: CGSize) {
        func normalized(_ point: CGPoint) -> CGPoint {
            let x = point.x / size.width, y = point.y / size.height
            if tool == .eraser { return CGPoint(x: x, y: y) }
            return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
        }
        let end = normalized(location)
        if tool == .eraser {
            if stroke == nil {
                stroke = NoteDrawing.Mark(erasing: [normalized(start)], width: currentWidth)
            }
            if stroke?.erasure?.last != end { stroke?.erasure?.append(end) }
            return
        }
        guard let markTool = NoteDrawing.Mark.Tool(rawValue: tool.rawValue) else { return }
        if stroke == nil {
            stroke = NoteDrawing.Mark(tool: markTool, color: currentRGB, width: currentWidth,
                                      points: [normalized(start)])
        }
        if tool.shape, let start = stroke?.points.first {
            stroke?.points = [start, end]
        } else if let last = stroke?.points.last,
                  hypot((end.x - last.x) * size.width, (end.y - last.y) * size.height) >= 1 {
            stroke?.points.append(end)
        }
    }

    func fill(at point: CGPoint, size: CGSize) {
        guard !isImage || image != nil,
              let fill = NoteDrawingFloodFill.mark(at: point, size: size, image: image,
                                                   marks: drawing.marks, color: currentRGB) else { return }
        var marks = drawing.marks
        if marks.last?.fillRegion == fill.fillRegion { marks.removeLast() }
        marks.append(fill)
        commit(marks)
    }

    func finishStroke(size: CGSize) {
        guard let stroke else { return }
        self.stroke = nil
        guard stroke.erasure == nil || eraserHitsInk(stroke, size: size) else { return }
        commit(drawing.marks + [stroke])
    }

    private func eraserHitsInk(_ eraser: NoteDrawing.Mark, size: CGSize) -> Bool {
        let canvas = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        var sweep = eraser.eraserFootprint(in: size).cgPath.intersection(canvas)
        for mark in drawing.marks.reversed() {
            if sweep.isEmpty { break }
            if mark.erasure != nil {
                let erased = mark.eraserFootprint(in: size).cgPath
                if sweep.boundingBoxOfPath.intersects(erased.boundingBoxOfPath) {
                    sweep = sweep.subtracting(erased)
                }
                continue
            }
            if let region = mark.fillRegion {
                if region.intersects(sweep, size: size) { return true }
                continue
            }
            let width = mark.lineWidth(in: size)
            let path = mark.path(in: size, lineWidth: width)
            let bounds = path.boundingRect.insetBy(dx: -width / 2, dy: -width / 2)
            guard sweep.boundingBoxOfPath.intersects(bounds) else { continue }
            let outline = path.strokedPath(mark.strokeStyle(width))
            if sweep.intersects(outline.cgPath) || (mark.fillColor != nil && sweep.intersects(path.cgPath)) { return true }
        }
        return false
    }
}

struct NoteDrawingCanvas: View {
    let session: NoteDrawingSession
    var image: CGImage?
    var isSketch = true
    var isInline = false

    var body: some View {
        GeometryReader { geometry in
            let ratio = image.map { CGFloat($0.width) / CGFloat($0.height) } ?? CGFloat(session.drawing.aspectRatio ?? 1)
            let width = max(1, min(geometry.size.width, geometry.size.height * ratio))
            let size = CGSize(width: width, height: width / ratio)
            NoteDrawingSurface(image: image, marks: session.drawing.marks + (session.stroke.map { [$0] } ?? []),
                               isSketch: isSketch, isInline: isInline)
                .frame(width: size.width, height: size.height)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { session.draw(from: $0.startLocation, to: $0.location, size: size) }
                    .onEnded { value in
                        if session.tool == .fill {
                            session.fill(at: value.location, size: size)
                            return
                        }
                        session.draw(from: value.startLocation, to: value.location, size: size)
                        session.finishStroke(size: size)
                    })
                .accessibilityElement()
                .accessibilityLabel("Canvas")
                .accessibilityIdentifier("drawing-canvas")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct NoteDrawingControls: View {
    private typealias Tool = NoteDrawingSession.Tool
    private enum InlinePanel: Equatable { case settings, export }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let session: NoteDrawingSession
    let onFinish: () -> Void
    let exporter: NoteDrawingExport
    let viewport: CGSize
    private let toolbarHeight: CGFloat = 56
    private let panelSpacing: CGFloat = 8
    private let bottomInset: CGFloat = 10
    @State private var settingsShown = false
    @State private var exportShown = false

    private var usesPhonePopover: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private var inlinePanel: InlinePanel? {
        if exportShown { return .export }
        if settingsShown && !usesPhonePopover { return .settings }
        return nil
    }

    private var panelTransition: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.96, anchor: .bottomLeading))
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if inlinePanel != nil {
                NoteEditorPanelDismissal {
                    settingsShown = false
                    exportShown = false
                }
            }
            VStack(alignment: .leading, spacing: panelSpacing) {
                ZStack(alignment: .bottomLeading) {
                    switch inlinePanel {
                    case .export:
                        NoteEditorActionPanel(width: min(248, availableWidth), height: panelHeight,
                                              id: "drawing-export-panel") {
                            NoteDrawingExportActions(drawing: session.drawing, exporter: exporter,
                                                     image: session.image, isImage: session.isImage,
                                                     onChoose: { exportShown = false })
                        }
                        .transition(panelTransition)
                    case .settings:
                        NoteDrawingToolSettings(session: session)
                            .frame(maxHeight: panelHeight, alignment: .bottomLeading)
                            .glassEffect(.regular, in: .rect(cornerRadius: NoteEditorPanelMetrics.menuCornerRadius))
                            .transition(panelTransition)
                    case nil:
                        EmptyView()
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: inlinePanel)
                toolbar
            }
            // Seven 44-point controls with 2-point spacing and 6-point end insets.
            .frame(maxWidth: min(332, availableWidth))
        }
        .padding(.horizontal, NoteEditorPanelMetrics.horizontalInset)
        .padding(.bottom, bottomInset)
    }

    private var availableWidth: CGFloat {
        max(0, viewport.width - 2 * NoteEditorPanelMetrics.horizontalInset)
    }

    private var panelHeight: CGFloat {
        NoteEditorPanelMetrics.maximumHeight(in: viewport, toolbarHeight: toolbarHeight,
                                             spacing: panelSpacing, bottomInset: bottomInset)
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            ForEach([NoteDrawingSession.Tool.pen, .marker, .fill, .eraser]) { tool in
                toolButton(tool)
            }
            toolButton(session.shape, showsShapes: true)
            Button {
                settingsShown = false
                exportShown.toggle()
            } label: {
                Image(systemName: "ellipsis")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(session.isImage ? Text("Export Image") : Text("Export Sketch"))
            .accessibilityIdentifier("drawing-export-menu")
            Button(action: onFinish) {
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Done")
            .accessibilityIdentifier("save-drawing")
        }
        .padding(6)
        .glassEffect(.regular, in: .rect(cornerRadius: AppLayout.cornerRadius))
    }

    @ViewBuilder private func toolButton(_ tool: Tool, showsShapes: Bool = false) -> some View {
        let button = Button {
            exportShown = false
            let open = !settingsShown || session.tool != tool
            if session.tool != tool { AppHaptics.play(.selection) }
            session.tool = tool
            settingsShown = open
        } label: {
            Image(systemName: tool.symbol)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(session.tool == tool ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: AppLayout.cornerRadius))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showsShapes ? Text("Shapes") : Text(tool.label))
        .accessibilityIdentifier(showsShapes ? "drawing-shapes" : "drawing-tool-\(tool.rawValue)")
        .accessibilityAddTraits(session.tool == tool ? .isSelected : [])
        if usesPhonePopover {
            button.popover(isPresented: Binding(
                get: { settingsShown && session.tool == tool },
                set: { if session.tool == tool { settingsShown = $0 } }
            ), arrowEdge: .bottom) {
                NoteDrawingToolSettings(session: session)
                    .frame(width: 302)
                    .presentationCompactAdaptation(.popover)
            }
        } else {
            button
        }
    }
}

private struct NoteDrawingToolSettings: View {
    typealias Tool = NoteDrawingSession.Tool
    @Environment(\.self) private var environment
    @Bindable var session: NoteDrawingSession
    private var tool: Tool { session.tool }

    var body: some View {
        ViewThatFits(in: .vertical) {
            settings.fixedSize(horizontal: false, vertical: true)
            ScrollView { settings }
                .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tool.label)
                .font(.headline)
            if tool.shape {
                HStack(spacing: 2) {
                    ForEach(Tool.allCases.filter(\.shape)) { shape in
                        Button {
                            guard session.tool != shape else { return }
                            session.shape = shape
                            session.tool = shape
                            AppHaptics.play(.selection)
                        } label: {
                            Image(systemName: shape.symbol)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(shape == session.tool ? Color.accentColor.opacity(0.16) : .clear,
                                            in: .rect(cornerRadius: AppLayout.cornerRadius))
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(shape.label)
                        .accessibilityAddTraits(shape == session.tool ? .isSelected : [])
                        .accessibilityIdentifier("drawing-tool-\(shape.rawValue)")
                    }
                }
            }
            if tool != .eraser {
                HStack(spacing: 0) {
                    ForEach(NoteDrawingSession.Ink.allCases) { ink in
                        Button {
                            guard session.currentRGB != ink.rawValue else { return }
                            session.currentRGB = ink.rawValue
                            AppHaptics.play(.selection)
                        } label: {
                            Circle()
                                .fill(Color(drawingRGB: ink.rawValue))
                                .strokeBorder(.primary.opacity(0.28))
                                .frame(width: 23, height: 23)
                                .overlay {
                                    if session.currentRGB == ink.rawValue {
                                        Circle().strokeBorder(.primary, lineWidth: 2)
                                            .frame(width: 31, height: 31)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ink.label)
                        .accessibilityAddTraits(session.currentRGB == ink.rawValue ? .isSelected : [])
                        .accessibilityIdentifier("ink-\(ink)")
                    }
                    customColorPicker
                }
            }
            if tool != .fill {
                HStack {
                    Text("Line Width")
                        .font(.subheadline)
                    Spacer()
                    Capsule()
                        .fill(tool == .eraser ? Color.secondary : Color(drawingRGB: session.currentRGB))
                        .strokeBorder(.primary.opacity(0.22), lineWidth: 0.5)
                        .frame(width: 38, height: max(2, session.currentWidth * 320))
                        .accessibilityHidden(true)
                }
                Slider(value: $session.currentWidth, in: NoteDrawingSession.widthRange) {
                    Text("Line Width")
                }
                .labelsHidden()
                .accessibilityIdentifier("drawing-width")
            }
        }
        .padding(16)
    }

    private var customColorPicker: some View {
        ColorPicker("Custom Color", selection: Binding(
            get: { Color(drawingRGB: session.currentRGB) },
            set: { session.currentRGB = $0.drawingRGB(in: environment) }
        ), supportsOpacity: false)
        .labelsHidden()
        .frame(maxWidth: .infinity, minHeight: 40)
        .accessibilityIdentifier("ink-custom")
    }
}

private extension Color {
    func drawingRGB(in environment: EnvironmentValues) -> UInt32 {
        let color = resolve(in: environment)
        func byte(_ channel: Float) -> UInt32 {
            UInt32((min(1, max(0, channel)) * 255).rounded())
        }
        return byte(color.red) << 16 | byte(color.green) << 8 | byte(color.blue)
    }

    init(drawingRGB rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255,
                  green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

extension NoteDrawing.Mark {
    func lineWidth(in size: CGSize) -> CGFloat {
        max(1, min(size.width, size.height) * width)
    }

    func strokeStyle(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    func eraserFootprint(in size: CGSize) -> Path {
        guard let erasure, let first = erasure.first else { return Path() }
        let diameter = lineWidth(in: size)
        if erasure.count == 1 {
            return Path(ellipseIn: CGRect(x: first.x * size.width - diameter / 2,
                                          y: first.y * size.height - diameter / 2,
                                          width: diameter, height: diameter))
        }
        return path(in: size, lineWidth: diameter).strokedPath(strokeStyle(diameter))
    }

    func path(in size: CGSize, lineWidth: CGFloat) -> Path {
        let locations = (erasure ?? points).map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        guard let start = locations.first, let end = locations.last else { return Path() }
        if locations.count == 1 || (locations.count == 2 && start == end) {
            return Path {
                $0.move(to: start)
                $0.addLine(to: CGPoint(x: start.x + 0.01, y: start.y))
            }
        }
        let bounds = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                            width: abs(end.x - start.x), height: abs(end.y - start.y))
        switch tool {
        case .pen, .marker:
            return Path { $0.addLines(locations) }
        case .rectangle:
            if bounds.isEmpty { return Path { $0.addLines([start, end]) } }
            return Path(bounds)
        case .ellipse:
            if bounds.isEmpty { return Path { $0.addLines([start, end]) } }
            return Path(ellipseIn: bounds)
        case .line, .arrow:
            return Path { path in
                path.move(to: start)
                path.addLine(to: end)
                if tool == .arrow {
                    let angle = atan2(end.y - start.y, end.x - start.x)
                    let length = min(hypot(end.x - start.x, end.y - start.y) * 0.45, lineWidth * 4)
                    for side in [-CGFloat.pi / 6, CGFloat.pi / 6] {
                        path.move(to: end)
                        path.addLine(to: CGPoint(x: end.x - cos(angle + side) * length,
                                                 y: end.y - sin(angle + side) * length))
                    }
                }
            }
        }
    }
}
