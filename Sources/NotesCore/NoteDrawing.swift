import CoreGraphics
import Foundation

public struct NoteDrawing: Codable, Equatable, Identifiable, Sendable {
    /// A normalized canvas mask. Rows are byte-aligned, most significant bit first.
    public struct FillRegion: Codable, Equatable, Sendable {
        public let width: Int
        public let height: Int
        public let compressedBits: Data

        public init(width: Int, height: Int, compressedBits: Data) {
            self.width = width
            self.height = height
            self.compressedBits = compressedBits
        }
    }

    public struct Mark: Codable, Equatable, Sendable {
        public enum Tool: String, Codable, Sendable {
            case pen, marker, line, arrow, ellipse, rectangle
        }

        public var tool: Tool
        public var color: UInt32
        public var fillColor: UInt32?
        /// Attached to an empty pen mark so older clients can still decode the note.
        public var fillRegion: FillRegion?
        /// A normalized eraser path stored on an empty pen mark for backward decoding.
        public var erasure: [CGPoint]?
        /// Width as a fraction of the shorter side of the canvas.
        public var width: Double
        /// Coordinates expressed as fractions of the canvas width and height.
        public var points: [CGPoint]

        public init(tool: Tool, color: UInt32, width: Double, points: [CGPoint]) {
            self.tool = tool
            self.color = color
            self.width = width
            self.points = points
        }

        public init(erasing locations: [CGPoint], width: Double) {
            self.init(tool: .pen, color: 0, width: width, points: [])
            erasure = locations
        }
    }

    public var id = UUID()
    public var marks: [Mark] = []
    /// Sketch proportions; absent in older notes, whose canvases were square.
    public var aspectRatio: Double?

    /// Reversible mark deltas, rather than a complete copy of every canvas.
    /// Optional so drawings saved before history was introduced still decode.
    public struct Edit: Codable, Equatable, Sendable {
        public var location: Int
        public var removed: [Mark]
        public var inserted: [Mark]
        public var trailingCount: Int

        var historyCost: Int {
            (removed + inserted).reduce(0) {
                $0 + $1.points.count + ($1.erasure?.count ?? 0) + (($1.fillRegion?.compressedBits.count ?? 0) + 15) / 16
            }
        }
    }
    public private(set) var undoHistory: [Edit]?
    public private(set) var redoHistory: [Edit]?

    public var canUndo: Bool { undoHistory?.isEmpty == false }
    public var canRedo: Bool { redoHistory?.isEmpty == false }
    public var hasRestorableContent: Bool { !marks.isEmpty || canUndo || canRedo }

    public init() {}

    /// Explicit deletion discards recoverable strokes as well as visible marks.
    /// Undoing an ordinary stroke instead keeps history for cross-device Redo.
    public mutating func removeAll() {
        marks.removeAll()
        clearHistory()
    }

    public mutating func commit(_ value: [Mark]) {
        guard value != marks else { return }
        var prefix = 0
        while prefix < min(marks.count, value.count), marks[prefix] == value[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(marks.count, value.count) - prefix,
              marks[marks.count - suffix - 1] == value[value.count - suffix - 1] { suffix += 1 }
        let edit = Edit(location: prefix, removed: Array(marks[prefix..<(marks.count - suffix)]),
                        inserted: Array(value[prefix..<(value.count - suffix)]), trailingCount: suffix)
        undoHistory = bounded((undoHistory ?? []) + [edit])
        redoHistory = nil
        marks = value
    }

    @discardableResult public mutating func undoStroke() -> Bool {
        guard var undo = undoHistory, let edit = undo.last else { return false }
        guard apply(edit, backwards: true) else { clearHistory(); return false }
        undo.removeLast()
        undoHistory = undo.isEmpty ? nil : undo
        redoHistory = bounded((redoHistory ?? []) + [edit])
        return true
    }

    @discardableResult public mutating func redoStroke() -> Bool {
        guard var redo = redoHistory, let edit = redo.last else { return false }
        guard apply(edit, backwards: false) else { clearHistory(); return false }
        redo.removeLast()
        redoHistory = redo.isEmpty ? nil : redo
        undoHistory = bounded((undoHistory ?? []) + [edit])
        return true
    }

    private mutating func apply(_ edit: Edit, backwards: Bool) -> Bool {
        let expected = backwards ? edit.inserted : edit.removed
        let replacement = backwards ? edit.removed : edit.inserted
        guard edit.location >= 0, edit.trailingCount >= 0, edit.location <= marks.count,
              expected.count <= marks.count - edit.location,
              edit.trailingCount == marks.count - edit.location - expected.count else { return false }
        let range = edit.location..<(edit.location + expected.count)
        guard Array(marks[range]) == expected else { return false }
        marks.replaceSubrange(range, with: replacement)
        return true
    }

    private mutating func clearHistory() { undoHistory = nil; redoHistory = nil }

    private func bounded(_ edits: [Edit]) -> [Edit]? {
        var result: [Edit] = []
        var points = 0
        // Bound both action count and duplicated stroke data. If a single large
        // operation exceeds the budget, retain the drawing but omit its history.
        for edit in edits.reversed().prefix(50) {
            let count = edit.historyCost
            guard count <= 100_000 - points else { break }
            points += count
            result.append(edit)
        }
        return result.isEmpty ? nil : Array(result.reversed())
    }
}
