import NotesCore
import SwiftUI

#if os(iOS)
import CoreHaptics
#endif

enum Palette {
    @MainActor static let presets: [(String, LocalizedStringKey)] = [
        ("system", "System Color"), ("blue", "Blue"), ("teal", "Teal"), ("violet", "Purple"),
        ("pink", "Pink"), ("green", "Green"), ("orange", "Orange"), ("red", "Red"),
    ]

    static func color(_ choice: String) -> Color? {
        switch choice {
        case "system": nil
        case "blue": .blue
        case "teal": .teal
        case "violet": .purple
        case "pink": .pink
        case "green": .green
        case "orange": .orange
        case "red": .red
        default: custom(choice)
        }
    }

    private static func custom(_ choice: String) -> Color? {
        guard choice.hasPrefix("#"), choice.count == 7, let hex = Int(choice.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double(hex >> 16) / 255,
                     green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }

    static func hex(_ color: Color) -> String {
        #if os(macOS)
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return "#007AFF" }
        let red = rgb.redComponent
        let green = rgb.greenComponent
        let blue = rgb.blueComponent
        #else
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil)
        #endif
        let values = [red, green, blue].map { Int(min(1, max(0, $0)) * 255) }
        return String(format: "#%02X%02X%02X", values[0], values[1], values[2])
    }
}

struct AppearanceSettings: View {
    @AppStorage("usesNewDesign") private var usesNewDesign = true
    @Environment(\.appSurfacePalette) private var surfaces
    @Environment(LibraryModel.self) private var library
    @Environment(\.locale) private var locale
    private var theme: Binding<AppTheme> { Binding(
        get: { AppTheme(rawValue: library.appearance.theme) ?? .system },
        set: { value in library.updateAppearance { $0.theme = value.rawValue } }
    ) }
    private var darkAppearance: Binding<String> { Binding(
        get: { AppAppearanceChoice.resolve(library.appearance.darkAppearance, dark: true).id },
        set: { value in library.updateAppearance { $0.darkAppearance = value } }
    ) }
    private var lightAppearance: Binding<String> { Binding(
        get: { AppAppearanceChoice.resolve(library.appearance.lightAppearance, dark: false).id },
        set: { value in library.updateAppearance { $0.lightAppearance = value } }
    ) }
    private var accent: Binding<String> { Binding(
        get: { library.appearance.accent },
        set: { value in library.updateAppearance { $0.accent = value } }
    ) }
    #if os(iOS)
    @AppStorage(AppHaptics.preference) private var haptics = true
    #endif
    @AppStorage(CloudLibrary.preference) private var syncNotesWithiCloud = false
    @State private var processing = ProcessingSettingsState()
    @State private var cloudStatus = CloudSyncStatus()
    @State private var retryingCloudSync = false
    @State private var backupPreviewShown = false
    @State private var saveFolderPickerShown = false

    private var defaultSaveFolderPath: String {
        if let id = library.defaultSaveFolderID {
            let path = library.snapshot.folderPath(to: id)
            if !path.isEmpty { return path.map { $0.displayName(in: locale) }.joined(separator: " › ") }
        }
        return locale.localized("Inbox")
    }

    var body: some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            form.fullScreenCover(isPresented: $backupPreviewShown) { LibraryBackupPreview() }
        } else {
            form.sheet(isPresented: $backupPreviewShown) { LibraryBackupPreview() }
        }
        #else
        form.sheet(isPresented: $backupPreviewShown) { LibraryBackupPreview() }
        #endif
    }

    private var form: some View {
        Form {
            #if os(macOS)
            MacUpdateSettings()
            #endif
            Section("Notes") {
                SettingsActionRow("Default Save Folder", value: defaultSaveFolderPath) {
                    saveFolderPickerShown = true
                }
                .accessibilityIdentifier("default-save-folder")
            }
            #if os(macOS)
            NotrailMCPSettings()
            #endif
            ProcessingSettings(state: processing)
            VoiceSettings()
            Section("Appearance") {
                Toggle("New layout on this device", isOn: $usesNewDesign)
                    .accessibilityIdentifier("app-new-layout")
                Picker("Theme", selection: theme) {
                    ForEach(AppTheme.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .accessibilityValue(Text(theme.wrappedValue.title))
                .accessibilityIdentifier("app-theme")
                if theme.wrappedValue != .dark {
                    Picker("Light Appearance", selection: lightAppearance) {
                        ForEach(AppAppearanceChoice.light) { Text($0.title).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityValue(Text(AppAppearanceChoice.resolve(lightAppearance.wrappedValue, dark: false).title))
                    .accessibilityIdentifier("light-appearance")
                }
                if theme.wrappedValue != .light {
                    Picker("Dark Appearance", selection: darkAppearance) {
                        ForEach(AppAppearanceChoice.dark) { Text($0.title).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityValue(Text(AppAppearanceChoice.resolve(darkAppearance.wrappedValue, dark: true).title))
                    .accessibilityIdentifier("dark-appearance")
                }
                Picker("Accent Color", selection: accent) {
                    ForEach(Palette.presets, id: \.0) { key, name in
                        accentOption(key == "system" && surfaces.tint != nil ? "Theme Default" : name, value: key)
                            .tag(key)
                    }
                    if accent.wrappedValue.hasPrefix("#") {
                        accentOption("Custom Color", value: accent.wrappedValue).tag(accent.wrappedValue)
                    }
                }
                .accessibilityIdentifier("app-accent")
                ColorPicker("Custom Tint", selection: Binding(
                    get: { Palette.color(accent.wrappedValue) ?? surfaces.tint ?? .accentColor },
                    set: { accent.wrappedValue = Palette.hex($0) }
                ), supportsOpacity: false)
                BackgroundSettingsLink(title: "Note Backgrounds", background: Binding(
                    get: { library.appearance.noteBackground },
                    set: { value in library.updateAppearance { $0.noteBackground = value } }
                ))
                BackgroundSettingsLink(title: "Folder Backgrounds", background: Binding(
                    get: { library.appearance.folderBackground },
                    set: { value in library.updateAppearance { $0.folderBackground = value } }
                ))
                AppIconSettingsLink()
            }
            #if os(iOS)
            if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
                Section("Feedback") {
                    Toggle("Haptic Feedback", isOn: $haptics)
                        .accessibilityIdentifier("haptic-feedback")
                }
            }
            #endif
            Section {
                SettingsActionRow("Library Backup") { backupPreviewShown = true }
                    .accessibilityIdentifier("backup-preview")
                Toggle("iCloud Sync", isOn: $syncNotesWithiCloud)
                    .onChange(of: syncNotesWithiCloud) { _, enabled in library.startCloudSync(fetch: enabled) }
                if syncNotesWithiCloud {
                    cloudStatusRows
                }
            } header: {
                Text("Library Data")
            } footer: {
                Text("Turn this on for devices signed in to the same Apple Account. Notes, folders, attachments, theme, accent, and backgrounds will sync in the background.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(surfaces.isCustom ? .hidden : .automatic)
        .background {
            if surfaces.isCustom { surfaces.workspace.ignoresSafeArea() }
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $processing.showDetail) { ModelSettings(state: processing) }
        .task(id: syncNotesWithiCloud) {
            guard syncNotesWithiCloud else {
                cloudStatus = CloudSyncStatus()
                return
            }
            while !Task.isCancelled {
                cloudStatus = await library.cloudSyncStatus()
                do { try await Task.sleep(for: .seconds(1)) }
                catch { break }
            }
        }
        .sheet(isPresented: $saveFolderPickerShown) {
            MoveSheet(defaultSaveFolderID: library.defaultSaveFolderID) { id in
                library.setDefaultSaveFolder(id)
            }
        }
    }

    @ViewBuilder
    private var cloudStatusRows: some View {
        LabeledContent("Pending Changes") {
            if let changes = cloudStatus.pendingChanges { Text(changes.formatted()) }
            else { Text("—").accessibilityLabel("Unknown") }
        }
        LabeledContent("Last Successful Sync") {
            if let date = cloudStatus.lastSuccess {
                Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
                    .multilineTextAlignment(.trailing)
            } else {
                Text("—").accessibilityLabel("Unavailable")
            }
        }
        if let issue = cloudStatus.issue {
            Label(cloudIssueMessage(issue), systemImage: "exclamationmark.icloud")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if cloudStatus.isWorking || retryingCloudSync {
            ProgressView("Syncing…")
                .controlSize(.small)
        }
        Button("Retry Sync", systemImage: "arrow.clockwise") {
            Task {
                retryingCloudSync = true
                defer { retryingCloudSync = false }
                await library.retryCloudSync()
                cloudStatus = await library.cloudSyncStatus()
            }
        }
        .disabled(cloudStatus.isWorking || retryingCloudSync)
    }

    private func cloudIssueMessage(_ issue: CloudSyncStatus.Issue) -> LocalizedStringKey {
        switch issue {
        case .unavailable: "iCloud is temporarily unavailable. Changes are saved on this device."
        case .differentAccount: "This library is linked to another Apple Account."
        case .localLibrary: "Notrail couldn’t read its local sync data."
        case .pendingUploads: "Some changes couldn’t be uploaded. They are saved on this device."
        case .pendingDownloads: "Some changes couldn’t be downloaded from iCloud."
        case .conflict: "Sync is paused for conflicting edits. Both versions were preserved."
        }
    }

    private func accentOption(_ name: LocalizedStringKey, value: String) -> some View {
        Label {
            Text(name)
        } icon: {
            if let color = Palette.color(value) ?? (value == "system" ? surfaces.tint : nil) {
                Image(size: CGSize(width: 16, height: 16)) { context in
                    context.fill(Path(ellipseIn: CGRect(x: 1, y: 1, width: 14, height: 14)), with: .color(color))
                }
                .renderingMode(.original)
            } else {
                Image(systemName: "gearshape")
            }
        }
    }
}

struct SettingsActionRow: View {
    let title: LocalizedStringKey
    let value: String?
    let action: () -> Void

    init(_ title: LocalizedStringKey, value: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.value = value
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack {
                if let value {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text(title)
                            Spacer()
                            Text(verbatim: value).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title)
                            Text(verbatim: value)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.head)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Text(title)
                    Spacer()
                }
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: value ?? ""))
    }
}

extension Folder {
    func displayName(in locale: Locale) -> String {
        if isInbox { return locale.localized("Inbox") }
        if isTrips { return locale.localized("Trips") }
        if isMeetings { return locale.localized("Meetings") }
        return name
    }
}

struct FolderSymbol: View {
    @Environment(\.appSurfacePalette) private var surfaces
    var icon: String
    var tint: String?

    var body: some View {
        Group {
            if let emoji = Self.emoji(in: icon) {
                Text(verbatim: emoji)
            } else {
                Image(systemName: Self.validSymbol(icon) ? icon : "folder")
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle((Palette.color(tint ?? "system") ?? surfaces.color(for: .navigation))
                        .map(AnyShapeStyle.init) ?? AnyShapeStyle(.tint))
            }
        }
        .accessibilityHidden(true)
    }

    static func emoji(in value: String) -> String? {
        guard let character = value.trimmingCharacters(in: .whitespacesAndNewlines).first else { return nil }
        let scalars = character.unicodeScalars
        guard let base = scalars.first, base.properties.isEmoji else { return nil }
        switch base.value {
        case 0x23, 0x2A, 0x30...0x39:
            guard scalars.last?.value == 0x20E3 else { return nil }
        default:
            guard base.properties.isEmojiPresentation || scalars.contains(where: { $0.value == 0xFE0F }) else { return nil }
        }
        return String(character)
    }

    static func validSymbol(_ icon: String) -> Bool {
        #if os(macOS)
        NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil
        #else
        UIImage(systemName: icon) != nil
        #endif
    }
}

struct TagChip: View {
    @Environment(\.appSurfacePalette) private var surfaces
    let tag: String
    var removable = false

    private static let palette: [Color] = [
        Color(red: 0.55, green: 0.65, blue: 0.85),
        Color(red: 0.60, green: 0.75, blue: 0.60),
        Color(red: 0.85, green: 0.70, blue: 0.50),
        Color(red: 0.85, green: 0.60, blue: 0.65),
        Color(red: 0.60, green: 0.80, blue: 0.80),
        Color(red: 0.75, green: 0.60, blue: 0.85),
    ]

    private var color: Color {
        if let ink = surfaces.color(for: .metadata) { return ink }
        let hash = NoteTag.key(tag).unicodeScalars.reduce(UInt64(5_381)) { partial, scalar in
            partial &* 33 &+ UInt64(scalar.value)
        }
        return Self.palette[Int(hash % UInt64(Self.palette.count))]
    }

    var body: some View {
        HStack(spacing: 5) {
            Text("#" + tag).lineLimit(1)
            if removable {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(surfaces.color(for: .metadata) ?? .primary)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(surfaces.color(for: .metadata) == nil ? 0.38 : 0.055),
                    in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .overlay { RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
            .strokeBorder(color.opacity(0.7), lineWidth: 0.5) }
    }
}

struct FolderEditor: View {
    private enum IconKind {
        case symbol, emoji
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryModel.self) private var library
    @State private var folder: Folder
    @State private var iconKind: IconKind
    @State private var symbolInput: String
    @State private var emojiInput: String

    private static let symbols = [
        "folder", "tray", "archivebox", "doc.text", "list.bullet.rectangle", "book.closed",
        "bookmark", "pencil", "paperclip", "calendar", "clock", "flag",
        "briefcase", "house", "person.crop.circle", "person.2", "graduationcap", "lightbulb",
        "desktopcomputer", "chevron.left.forwardslash.chevron.right", "wrench.and.screwdriver", "chart.bar", "gift", "cart",
        "heart", "star", "sparkles", "bell", "lock", "shield",
        "camera", "photo", "film", "mic", "music.note", "paintbrush",
        "map", "globe", "airplane", "paperplane", "car.side", "tram",
        "leaf", "sun.max", "moon.stars", "mountain.2", "cup.and.saucer", "fork.knife",
    ]

    private static let emojiPresets = [
        "📁", "🗂️", "📌", "📎", "📝", "📚",
        "💼", "🏠", "👥", "🎓", "💡", "💻",
        "🎨", "📷", "🎬", "🎵", "🎮", "🎁",
        "❤️", "⭐", "✨", "🔥", "🔒", "💎",
        "✈️", "🗺️", "🌍", "🌿", "☀️", "🌙",
        "⛰️", "🏖️", "☕", "🍽️", "🐾", "🚀",
    ]

    init(folder: Folder) {
        _folder = State(initialValue: folder)
        let emoji = FolderSymbol.emoji(in: folder.icon)
        _iconKind = State(initialValue: emoji == nil ? .symbol : .emoji)
        _symbolInput = State(initialValue: emoji == nil && !Self.symbols.contains(folder.icon) ? folder.icon : "")
        _emojiInput = State(initialValue: emoji.flatMap { Self.emojiPresets.contains($0) ? nil : $0 } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Folder") {
                    HStack {
                        FolderSymbol(icon: folder.icon, tint: folder.tint)
                        TextField("Title", text: $folder.name)
                    }
                }
                Section("Icon") {
                    Picker("Icon", selection: $iconKind) {
                        Text("Symbols").tag(IconKind.symbol)
                        Text("Emoji").tag(IconKind.emoji)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("folder-icon-mode")

                    iconGrid

                    if iconKind == .symbol {
                        TextField("Custom SF Symbol", text: customIconInput)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .accessibilityIdentifier("folder-icon-symbol-input")
                        Picker("Icon Color", selection: Binding(
                            get: { folder.tint ?? "system" },
                            set: { folder.tint = $0 == "system" ? nil : $0 }
                        )) {
                            ForEach(Palette.presets, id: \.0) { key, name in
                                Text(name).tag(key)
                            }
                        }
                        .accessibilityIdentifier("folder-icon-color")
                    } else {
                        TextField("Type or paste an emoji", text: customIconInput)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("folder-icon-emoji-input")
                    }
                }
                Section("Appearance") {
                    BackgroundSettingsLink(title: "Folder Background", background: $folder.background,
                                           fallback: library.appearance.folderBackground)
                        .accessibilityIdentifier("folder-background")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(library.snapshot.folders.contains { $0.id == folder.id } ? "Edit Folder Screen" : "New Folder")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        folder.name = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if folder.icon.isEmpty { folder.icon = "folder" }
                        if library.saveFolder(folder) { AppHaptics.play(.success) }
                        dismiss()
                    }
                    .accessibilityIdentifier("folder-editor-done")
                    .disabled(folder.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(width: 470, height: 650)
        #endif
    }

    private var customIconInput: Binding<String> {
        switch iconKind {
        case .symbol:
            Binding(get: { symbolInput }, set: { input in
                symbolInput = input
                let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, FolderSymbol.validSymbol(name) { selectIcon(name, keepingInput: .symbol) }
            })
        case .emoji:
            Binding(get: { emojiInput }, set: { input in
                emojiInput = input
                if let emoji = FolderSymbol.emoji(in: input) { selectIcon(emoji, keepingInput: .emoji) }
            })
        }
    }

    private func selectIcon(_ icon: String, keepingInput: IconKind? = nil) {
        folder.icon = icon
        if keepingInput != .symbol { symbolInput = "" }
        if keepingInput != .emoji { emojiInput = "" }
    }

    private var iconCellHeight: CGFloat {
        #if os(macOS)
        32
        #else
        38
        #endif
    }

    private var iconGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 42), spacing: 6)], spacing: 6) {
            ForEach(iconKind == .symbol ? Self.symbols : Self.emojiPresets, id: \.self) { icon in
                let selected = folder.icon == icon
                Button {
                    selectIcon(icon)
                    if !selected { AppHaptics.play(.selection) }
                } label: {
                    Group {
                        switch iconKind {
                        case .symbol:
                            Image(systemName: icon)
                                .symbolRenderingMode(.monochrome)
                                .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        case .emoji:
                            Text(verbatim: icon)
                        }
                    }
                    .font(.title3)
                    .frame(maxWidth: .infinity, minHeight: iconCellHeight)
                    .background(selected ? Color.accentColor.opacity(0.15) : .clear,
                                in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("folder-icon-option-\(icon)")
                .accessibilityLabel(Text(verbatim: icon))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}
