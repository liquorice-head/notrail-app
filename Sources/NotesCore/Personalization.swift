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

    /// Photos and the system canvas do not display the stored color.
    public var backdropRGB: UInt32? {
        guard style != .system, style != .image, color.count == 7, color.hasPrefix("#") else { return nil }
        return UInt32(color.dropFirst(), radix: 16)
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

public struct AppearanceStylePreference: Codable, Equatable, Sendable {
    public let style: String?
    public let modified: Date

    public init(style: String?, modified: Date) {
        self.style = style
        self.modified = modified
    }
}

public struct LibraryAppearance: Codable, Equatable, Sendable {
    public var theme = "system"
    public var darkAppearance: String?
    var darkAppearanceModified: Date?
    public var lightAppearance: String?
    var lightAppearanceModified: Date?
    public var accent = "system"
    public var speechHighlight: String?
    var speechHighlightModified: Date?
    public var noteBackground: LibraryBackground?
    public var folderBackground: LibraryBackground?
    public var modified = Date()

    public init() {}
    public var assets: [Attachment] { (noteBackground?.assets ?? []) + (folderBackground?.assets ?? []) }

    var darkAppearancePreference: AppearanceStylePreference? {
        appearancePreference(darkAppearance, modified: darkAppearanceModified)
    }

    var lightAppearancePreference: AppearanceStylePreference? {
        appearancePreference(lightAppearance, modified: lightAppearanceModified)
    }

    private func appearancePreference(_ style: String?, modified styleModified: Date?) -> AppearanceStylePreference? {
        guard let date = styleModified ?? (style == nil ? nil : modified) else { return nil }
        return AppearanceStylePreference(style: style, modified: date)
    }
}
