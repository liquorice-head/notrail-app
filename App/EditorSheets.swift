import NotesCore
import SwiftUI

struct LockForm: View {
    enum Mode: String, Identifiable {
        case protect, unlock, removeProtection, recoverCloudEdit
        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .protect: "Protect Note"
            case .unlock: "Unlock"
            case .removeProtection: "Remove Protection"
            case .recoverCloudEdit: "Recover Offline Edit"
            }
        }

        var confirmationTitle: LocalizedStringKey {
            switch self {
            case .protect: "Protect"
            case .unlock: "Open"
            case .removeProtection: "Remove"
            case .recoverCloudEdit: "Recover Edit"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryModel.self) private var library
    let id: UUID
    let mode: Mode
    private let deviceUnlock = NoteDeviceUnlock.available
    @State private var password = ""
    @State private var confirmation = ""
    @State private var remember = true
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if mode == .recoverCloudEdit {
                    Text("Enter the note password to save the offline edit in Version History.")
                }
                SecureField(mode == .protect ? "Password (at least 8 characters)" : "Note Password", text: $password)
                if mode == .protect {
                    SecureField("Confirm Password", text: $confirmation)
                    if let deviceUnlock {
                        Toggle(isOn: $remember) { Text(deviceUnlock.title) }
                    }
                }
                if let errorMessage { Text(verbatim: errorMessage).foregroundStyle(.red) }
                if busy { ProgressView() }
            }
            .formStyle(.grouped)
            .navigationTitle(mode.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode.confirmationTitle) {
                        busy = true
                        errorMessage = nil
                        Task {
                            defer { busy = false }
                            switch mode {
                            case .protect:
                                await library.protect(id, password: password, remember: remember && deviceUnlock != nil)
                                if library.record(id)?.sealed != nil { dismiss() }
                            case .unlock:
                                if await library.unlock(id, password: password) { dismiss() }
                                else { errorMessage = AppLocalization.text("Incorrect password.") }
                            case .recoverCloudEdit:
                                do {
                                    if try await library.resolveCloudProtectionConflict(id, password: password) { dismiss() }
                                    else { errorMessage = AppLocalization.text("Incorrect password.") }
                                } catch CloudLibrary.ProtectionRecoveryError.conflictChanged {
                                    errorMessage = AppLocalization.text("The iCloud conflict changed. Check the note and try again.")
                                } catch {
                                    errorMessage = AppLocalization.message(for: error)
                                }
                            case .removeProtection:
                                do {
                                    if try await library.removeProtection(id, password: password) { dismiss() }
                                    else { errorMessage = AppLocalization.text("Incorrect password.") }
                                } catch { errorMessage = AppLocalization.message(for: error) }
                            }
                        }
                    }
                    .disabled(busy || password.isEmpty || (mode == .protect && (password != confirmation || password.count < 8)))
                }
            }
        }
        .interactiveDismissDisabled(busy)
        #if os(macOS)
        .frame(width: 460, height: 260)
        #endif
    }
}

struct MoveSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(LibraryModel.self) private var library
    private let purpose: Purpose
    private let onDestination: (UUID?) -> Void

    @State private var collapsed: Set<UUID> = []

    private enum Purpose {
        case moveNote
        case moveFolder(Folder)
        case setDefaultSaveFolder(UUID?)

        var title: LocalizedStringKey {
            switch self {
            case .moveNote: "Move to Folder"
            case .moveFolder: "Move Folder"
            case .setDefaultSaveFolder: "Save Folder"
            }
        }
    }

    private var movingFolder: Folder? {
        if case .moveFolder(let folder) = purpose { folder } else { nil }
    }

    private var selectedDestination: UUID? {
        if case .setDefaultSaveFolder(let id) = purpose { id } else { nil }
    }

    init(onMove: @escaping (UUID) -> Void) {
        purpose = .moveNote
        onDestination = { if let id = $0 { onMove(id) } }
    }

    init(movingFolder: Folder, onMove: @escaping (UUID?) -> Void) {
        purpose = .moveFolder(movingFolder)
        onDestination = onMove
    }

    init(defaultSaveFolderID: UUID?, onSelect: @escaping (UUID) -> Void) {
        purpose = .setDefaultSaveFolder(defaultSaveFolderID)
        onDestination = { if let id = $0 { onSelect(id) } }
    }

    var body: some View {
        NavigationStack {
            List {
                if let movingFolder {
                    destinationButton(to: nil) {
                        Label("Top Level", systemImage: "tray")
                    }
                    .padding(.leading, disclosureWidth)
                    .disabled(movingFolder.parentID == nil)
                    .accessibilityIdentifier("move-target-root")
                }
                ForEach(destinations) { row in
                    destinationRow(row)
                }
            }
            .navigationTitle(Text(purpose.title))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 400, height: 380)
        #endif
    }

    private func destinationRow(_ row: Destination) -> some View {
        let name = row.folder.displayName(in: locale)
        let identifier = row.folder.isInbox ? "inbox-\(row.folder.parentID?.uuidString ?? "root")" : row.folder.name
        let selected = row.id == selectedDestination
        return HStack(spacing: 0) {
            if row.hasChildren {
                Button {
                    withAnimation(reduceMotion ? nil : .folderDisclosure) {
                        if !collapsed.insert(row.id).inserted { collapsed.remove(row.id) }
                    }
                } label: {
                    DisclosureChevron(expanded: !collapsed.contains(row.id))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: disclosureWidth)
                        .frame(maxHeight: .infinity)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: name))
                .accessibilityValue(collapsed.contains(row.id) ? Text("Collapsed") : Text("Expanded"))
                .accessibilityIdentifier("move-disclosure-\(identifier)")
            } else {
                Color.clear.frame(width: disclosureWidth).accessibilityHidden(true)
            }
            destinationButton(to: row.id) {
                HStack {
                    Label {
                        Text(verbatim: name)
                    } icon: {
                        FolderSymbol(icon: row.folder.icon, tint: row.folder.tint)
                    }
                    if selected {
                        Spacer()
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
            }
            .disabled(movingFolder?.parentID == row.id)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("move-target-\(identifier)")
        }
        .padding(.leading, CGFloat(min(row.depth, 6)) * 14)
    }

    private func destinationButton<Label: View>(to parent: UUID?, @ViewBuilder label: () -> Label) -> some View {
        Button {
            dismiss()
            onDestination(parent)
        } label: {
            label()
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    #if os(macOS)
    private let disclosureWidth: CGFloat = 26
    private let rowHeight: CGFloat = 28
    #else
    private let disclosureWidth: CGFloat = 44
    private let rowHeight: CGFloat = 44
    #endif

    private struct Destination: Identifiable {
        let folder: Folder
        let depth: Int
        let hasChildren: Bool
        var id: UUID { folder.id }
    }

    private var destinations: [Destination] {
        let movingFolder = self.movingFolder
        let allFolders = library.snapshot.folders.filter { !$0.isTrips && (movingFolder == nil || !$0.isMeetings) }
        let excludedInboxes = movingFolder == nil ? [] : allFolders.filter(\.isInbox)
        let inboxParents = Dictionary(uniqueKeysWithValues: excludedInboxes.map { ($0.id, $0.parentID) })
        let folders = allFolders.filter { inboxParents[$0.id] == nil }
        let ids = Set(folders.map(\.id))

        func parentID(of folder: Folder) -> UUID? {
            // Keep existing children of adopted Inbox folders reachable.
            if let parent = folder.parentID, let ancestor = inboxParents[parent] { return ancestor }
            return folder.parentID
        }

        let children = Dictionary(grouping: folders, by: parentID(of:))
        var excluded: Set<UUID> = []
        if let movingFolder {
            var stack = [movingFolder.id]
            while let id = stack.popLast() {
                guard excluded.insert(id).inserted else { continue }
                stack.append(contentsOf: children[id, default: []].map(\.id))
            }
        }
        var result: [Destination] = []
        var visited = excluded

        func appendBranch(_ root: Folder) {
            var stack = [(folder: root, depth: 0, visible: true)]
            while let item = stack.popLast() {
                guard visited.insert(item.folder.id).inserted else { continue }
                let nested = children[item.folder.id, default: []].filter { !excluded.contains($0.id) }
                if item.visible {
                    result.append(Destination(folder: item.folder, depth: item.depth, hasChildren: !nested.isEmpty))
                }
                let visible = item.visible && !collapsed.contains(item.folder.id)
                for child in nested.reversed() {
                    stack.append((child, item.depth + 1, visible))
                }
            }
        }

        for folder in folders where parentID(of: folder).map(ids.contains) != true {
            appendBranch(folder)
        }
        // Keep folders reachable even if an imported parent chain contains a cycle.
        for folder in folders where !visited.contains(folder.id) {
            appendBranch(folder)
        }
        return result
    }
}
