import Foundation

extension Trip {
    /// One projection drives both the day rows and the document icons in the booking summary.
    public struct TimelineContent: Sendable {
        public struct Entry: Sendable {
            public let task: MarkdownBlock?
            public fileprivate(set) var details: [MarkdownBlock]
        }

        /// Always computed from the unfiltered day. Hide Completed affects rows,
        /// but it must not move events on the chart or reset the progress ring.
        public struct Activity: Equatable, Sendable {
            public private(set) var starts = Array(repeating: 0, count: 12)
            public private(set) var completed = 0
            public private(set) var total = 0

            public init(blocks: [MarkdownBlock], bookingDocuments: [BookingDocumentItem]) {
                for block in blocks {
                    guard case .checklist(let done) = block.kind else { continue }
                    count(time: Day.leadingTime(in: block.text), done: done)
                }
                for document in bookingDocuments {
                    count(time: document.time, done: document.isCompleted)
                }
            }

            private mutating func count(time: String?, done: Bool) {
                total += 1
                if done { completed += 1 }
                guard let time, let hour = Int(time.prefix(2)), (0..<24).contains(hour) else { return }
                starts[hour / 2] += 1
            }
        }

        public let entries: [Entry]
        public let bookingDocuments: [BookingDocumentItem]

        public init(blocks: [MarkdownBlock], bookingDocuments: [BookingDocumentItem] = [], hidesCompleted: Bool = false) {
            var result = [Entry]()
            var parents = [(indent: Int, index: Int)]()
            func append(_ block: MarkdownBlock) {
                let indent = block.raw.prefix(while: \.isWhitespace).count
                while let last = parents.last, last.indent >= indent { parents.removeLast() }
                if case .checklist = block.kind {
                    parents.append((indent, result.count))
                    result.append(Entry(task: block, details: []))
                } else if let owner = parents.last {
                    result[owner.index].details.append(block)
                } else {
                    result.append(Entry(task: nil, details: [block]))
                }
            }
            for block in blocks {
                block.forEachTripDetail(append)
            }
            entries = hidesCompleted ? result.filter { $0.task?.kind != .checklist(true) } : result
            self.bookingDocuments = hidesCompleted ? bookingDocuments.filter { !$0.isCompleted } : bookingDocuments
        }

        public var documentIDs: Set<UUID> {
            var files = Set(bookingDocuments.map(\.attachmentID))
            for entry in entries {
                for block in entry.details where block.kind == .paragraph {
                    if let id = NoteAttachmentReference.id(in: block.text) { files.insert(id) }
                }
            }
            return files
        }
    }
}

extension MarkdownBlock {
    /// Consecutive lines in one paragraph can belong to different checklist levels.
    /// The timeline, Now and ticket activities must agree on the owner of each line.
    func forEachTripDetail(_ visit: (MarkdownBlock) -> Void) {
        guard kind == .paragraph, lines.count > 1 else {
            visit(self)
            return
        }
        for line in text.components(separatedBy: "\n") {
            if let detail = MarkdownBlock.parse(line).first { visit(detail) }
        }
    }
}
