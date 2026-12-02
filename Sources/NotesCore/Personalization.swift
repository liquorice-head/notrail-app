import Foundation

/// Portable values only. Images live in the library and travel as CloudKit assets.
public struct LibraryBackground: Codable, Equatable, Sendable {
    public enum Style: String, Codable, CaseIterable, Sendable {
        case system, color, dots, grid, lines, image
    }
    public enum ImageLayout: String, Codable, CaseIterable, Sendable { case fill, tile }

    public var style: Style
    public var color: String
    public var image: Attachment?
    public var imageLayout: ImageLayout
    public var imageScale: Double

    public init(style: Style = .system, color: String = "#F5F0E6", image: Attachment? = nil,
                imageLayout: ImageLayout = .fill, imageScale: Double = 1) {
        self.style = style
        self.color = color
        self.image = image
        self.imageLayout = imageLayout
        self.imageScale = imageScale
    }

    public var assets: [Attachment] { style == .image ? image.map { [$0] } ?? [] : [] }
}

/// The presence of this record distinguishes a reset from an unset preference.
public struct SpeechHighlightPreference: Codable, Equatable, Sendable {
    public let color: String?
    public let modified: Date

    public init(color: String?, modified: Date) {
        self.color = color
        self.modified = modified
    }
}

public struct LibraryAppearance: Codable, Equatable, Sendable {
    public var theme = "system"
    public var accent = "system"
    public var speechHighlight: String?
    var speechHighlightModified: Date?
    public var noteBackground: LibraryBackground?
    public var folderBackground: LibraryBackground?
    public var modified = Date()

    public init() {}
    public var assets: [Attachment] { (noteBackground?.assets ?? []) + (folderBackground?.assets ?? []) }
}
