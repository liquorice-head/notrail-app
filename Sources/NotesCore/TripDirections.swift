import Foundation

public extension Trip {
    /// A readable, indented Markdown fence travels with its checklist item.
    /// Older clients preserve it as code without interpreting steps as tasks or place links.
    struct Directions: Equatable, Sendable {
        public var origin: String
        public var journey: String
        public var instructions: String
        public var sources: [URL]

        public init(origin: String = "", journey: String = "", instructions: String = "", sources: [URL] = []) {
            self.origin = origin
            self.journey = journey
            self.instructions = instructions
            self.sources = sources
        }

        public static func isValidSource(_ url: URL) -> Bool {
            ["https", "http"].contains(url.scheme?.lowercased() ?? "")
                && url.host?.isEmpty == false && url.user == nil && url.password == nil
        }

        private static let marker = "notrail-directions"

        fileprivate static func isDirectionsBlock(_ block: MarkdownBlock) -> Bool {
            guard block.kind == .code else { return false }
            let opening = block.raw.prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
            return opening.drop(while: { $0 == opening.first }) == marker
        }

        /// Only collapse a unique, editable fence. Leave every ambiguous or
        /// unsupported block readable, including a valid fence next to a damaged one.
        public static func displayRoute(in details: [MarkdownBlock]) -> (line: Int, route: Self)? {
            let markers = details.filter(isDirectionsBlock)
            guard markers.count == 1, let block = markers.first, let route = Self(block: block) else { return nil }
            return (block.id, route)
        }

        public init?(block: MarkdownBlock) {
            guard Self.isDirectionsBlock(block) else { return nil }
            let lines = block.raw.components(separatedBy: "\n")
            let indent = lines[0].prefix { $0 == " " || $0 == "\t" }
            let fence = lines[0].dropFirst(indent.count).prefix { $0 == "`" || $0 == "~" }
            guard lines.count >= 5, lines.last?.trimmingCharacters(in: .whitespaces) == String(fence),
                  lines.dropFirst().allSatisfy({ $0.isEmpty || $0.hasPrefix(indent) }) else { return nil }
            let content = lines.dropFirst().dropLast().map { String($0.dropFirst(indent.count)) }
            guard content[0].hasPrefix("From:"), content[1].hasPrefix("Journey:"),
                  let divider = content.firstIndex(of: "Directions:"), divider >= 2 else { return nil }
            var urls: [URL] = []
            for line in content[2..<divider] {
                guard line.hasPrefix("Source: "), let url = URL(string: String(line.dropFirst("Source: ".count))),
                      Self.isValidSource(url) else { return nil }
                urls.append(url)
            }
            func value(_ line: String, after field: String) -> String {
                let suffix = line.dropFirst(field.count)
                return String(suffix.dropFirst(suffix.first == " " ? 1 : 0))
            }
            self.init(origin: value(content[0], after: "From:"), journey: value(content[1], after: "Journey:"),
                      instructions: content.dropFirst(divider + 1).joined(separator: "\n"), sources: urls)
        }

        fileprivate func lines(indent: String) -> [String] {
            let steps = instructions.components(separatedBy: "\n")
            // A pasted Markdown example cannot close our fence or add a checklist item.
            let longest = steps.map { $0.trimmingCharacters(in: .whitespaces).prefix { $0 == "`" }.count }.max() ?? 0
            let fence = String(repeating: "`", count: max(3, longest + 1))
            var result = [fence + Self.marker, "From: " + origin, "Journey: " + journey]
            result += sources.map { "Source: " + $0.absoluteString }
            result += ["Directions:"] + steps + [fence]
            return result.map { $0.isEmpty ? "" : indent + $0 }
        }
    }
}

public extension Trip.MarkdownChecklistItem {
    var destinationTitle: String { Self.destinationTitle(from: title) }

    static func destinationTitle(from title: String) -> String {
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let clock = label.prefixMatch(of: #/(?:[01]?[0-9]|2[0-3]):[0-5][0-9](?![0-9])\s*[-–—]?\s*/#)
        else { return label }
        return String(label[clock.range.upperBound...])
    }

    /// Ignore literal links pasted into directions and coordinates belonging to child tasks.
    var mapCoordinate: Trip.Coordinate? {
        let blocks = MarkdownBlock.parse(detailLines.joined(separator: "\n"))
        let urls = blocks.filter { $0.kind != .code }.flatMap { block in
            block.lines.compactMap { index -> URL? in
                guard directDetailLines.contains(line + 1 + index),
                      let text = try? AttributedString(markdown: detailLines[index],
                                                       options: .init(interpretedSyntax: .inlineOnly)) else { return nil }
                return text.runs.lazy.compactMap(\.link).first
            }
        }
        return urls.lazy.compactMap(Trip.Coordinate.init(geoURL:)).first
            ?? urls.lazy.compactMap(Trip.Coordinate.init(mapURL:)).first
    }
}

public extension Trip.Day {
    /// Omit the item ID when adding a new stop at the end of the plan.
    func suggestedOrigin(for id: UUID? = nil) -> String? {
        let items = markdownChecklistItems
        let index: Int
        if let id {
            guard let position = items.firstIndex(where: { $0.id == id }) else { return nil }
            index = position
        } else {
            index = items.endIndex
        }
        let placeIDs = Set(places.map(\.id))
        return items[..<index].last {
            !$0.destinationTitle.isEmpty && (placeIDs.contains($0.id) || $0.mapCoordinate != nil)
        }?.destinationTitle
    }

    func directions(for id: UUID) -> Trip.Directions? {
        guard let block = directionsLayout(for: id)?.block else { return nil }
        return Trip.Directions(block: block)
    }

    @discardableResult
    mutating func setDirections(_ directions: Trip.Directions?, for id: UUID) -> Bool {
        guard let layout = directionsLayout(for: id) else { return false }
        var replacement: [String] = []
        if let directions {
            guard !directions.origin.contains(where: \.isNewline), !directions.journey.contains(where: \.isNewline),
                  directions.sources.allSatisfy(Trip.Directions.isValidSource) else { return false }
            let indent = String(layout.owner.raw.prefix { $0 == " " || $0 == "\t" }) + "  "
            replacement = directions.lines(indent: indent)
        }
        if layout.block.flatMap(Trip.Directions.init(block:)) == directions { return true }
        var lines = markdownSource.components(separatedBy: "\n")
        let start = layout.owner.lines.upperBound
        lines.replaceSubrange(layout.block?.lines ?? (start..<start), with: replacement)
        var updated = self
        updated.markdown = lines.joined(separator: "\n")
        guard updated.directions(for: id) == directions else { return false }
        self = updated
        return true
    }

    private func directionsLayout(for id: UUID) -> (owner: MarkdownBlock, block: MarkdownBlock?)? {
        guard let item = markdownChecklistItems.first(where: { $0.id == id }) else { return nil }
        let blocks = MarkdownBlock.parse(markdownSource)
        guard let index = blocks.firstIndex(where: { $0.id == item.line }) else { return nil }
        let owner = blocks[index]
        let end = owner.lines.upperBound + item.detailLines.count
        var found: MarkdownBlock?
        for block in blocks.dropFirst(index + 1) {
            if block.id >= end { break }
            if item.directDetailLines.contains(block.id), Trip.Directions.isDirectionsBlock(block) {
                // Never overwrite a second, malformed, or unsupported version of the block.
                guard found == nil, block.lines.upperBound <= end, Trip.Directions(block: block) != nil else { return nil }
                found = block
            }
        }
        return (owner, found)
    }
}
