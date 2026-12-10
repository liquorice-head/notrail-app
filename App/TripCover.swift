import ImageIO
import NotesCore
import SwiftUI

struct TripCoverHeader: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var image: CGImage?
    let cover: Trip.Cover
    let file: URL?
    let compact: Bool
    let change: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geometry in
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let image {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .scaledToFill()
                        } else {
                            ZStack {
                                Color.primary.opacity(0.06)
                                Label("Photo unavailable", systemImage: "photo")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    if let change {
                        Button(action: change) {
                            Label("Change Cover", systemImage: "photo.on.rectangle")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .foregroundStyle(.white)
                                .background(.black.opacity(0.67),
                                            in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                        }
                        .buttonStyle(.plain)
                        .padding(10)
                        .accessibilityIdentifier("trip-change-cover")
                    }
                }
            }
            .frame(height: compact ? 154 : 176)
            .clipShape(RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            HStack(spacing: 5) {
                Link(cover.author, destination: cover.sourceURL)
                    .accessibilityLabel(Text("\(cover.author), photo source"))
                Text("·").accessibilityHidden(true)
                Link(cover.licenseName, destination: cover.licenseURL)
            }
            .font(.caption2)
            .tint(.secondary)
        }
        .task(id: file) {
            image = nil
            await loadImage()
        }
        .task(id: scenePhase) {
            if scenePhase == .active && image == nil { await loadImage() }
        }
    }

    private func loadImage() async {
        guard let file, let loaded = await NoteDrawingImage.load(file, maxSize: 1800), !Task.isCancelled else { return }
        image = loaded
    }
}

struct TripCoverPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFocused: Bool
    @State private var query: String
    @State private var searched = false
    @State private var photos: [Photo] = []
    @State private var selection: Photo.ID?
    @State private var searching = false
    @State private var saving = false
    @State private var searchError: String?
    @State private var saveError: String?
    @State private var searchTask: Task<Void, Never>?
    let accent: Color
    private let save: (TripCoverCandidate, Data) async throws -> Void

    init(destination: String, accent: Color, save: @escaping (TripCoverCandidate, Data) async throws -> Void) {
        let city = destination.split(separator: ",", maxSplits: 1).first ?? ""
        _query = State(initialValue: city.trimmingCharacters(in: .whitespacesAndNewlines))
        self.accent = accent
        self.save = save
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    searchField
                    results
                    if !photos.isEmpty {
                        Link("Photos from Wikimedia Commons", destination: URL(string: "https://commons.wikimedia.org/")!)
                            .font(.caption)
                            .tint(.secondary)
                    }
                }
                .padding(16)
            }
            .navigationTitle("Choose a Cover")
            .scrollDismissesKeyboard(.interactively)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use Photo", action: saveSelection)
                        .keyboardShortcut(.defaultAction)
                        .disabled(selection == nil || searching || saving)
                        .accessibilityIdentifier("trip-use-cover")
                }
            }
            .alert("Couldn’t Save Cover", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
        .tint(accent)
        .task {
            if !searched && !searching { startSearch() }
        }
        .onDisappear { searchTask?.cancel() }
        .interactiveDismissDisabled(saving)
        #if os(macOS)
        .frame(width: 620, height: 540)
        #endif
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search city", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit(startSearch)
                    .accessibilityIdentifier("trip-cover-city")
            }
            .padding(11)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))

            Button("Search", action: startSearch)
                .disabled(trimmedQuery.isEmpty || searching || saving)
        }
        .disabled(saving)
    }

    @ViewBuilder private var results: some View {
        if saving {
            ProgressView("Saving Photo…")
        } else if searching {
            ProgressView("Finding Photos…")
        } else if let searchError {
            ContentUnavailableView {
                Label("Photos Unavailable", systemImage: "photo.on.rectangle.angled")
            } description: {
                Text(searchError)
            }
        } else if photos.isEmpty && searched {
            ContentUnavailableView {
                Label("No Photos Found", systemImage: "photo.on.rectangle.angled")
            } description: {
                Text("Try another city name.")
            }
        }

        if !photos.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 12)], alignment: .leading, spacing: 12) {
                ForEach(photos) { photo in
                    photoTile(photo)
                }
            }
            .disabled(saving)
        }
    }

    private func photoTile(_ photo: Photo) -> some View {
        let selected = selection == photo.id
        return Button {
            selection = photo.id
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                GeometryReader { geometry in
                    Image(decorative: photo.preview, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
                .frame(height: 109)
                .clipShape(RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(colorScheme == .dark ? .black : .white, accent)
                            .padding(6)
                            .accessibilityHidden(true)
                    }
                }
                Text(photo.candidate.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                Text(photo.candidate.author)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? accent.opacity(0.10) : .clear,
                        in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("trip-cover-photo-\(photo.id)")
        .contextMenu {
            Link("Photo Source", destination: photo.candidate.sourceURL)
            Link("Photo License", destination: photo.candidate.licenseURL)
        }
    }

    private func startSearch() {
        let city = trimmedQuery
        guard !city.isEmpty, !searching, !saving else { return }
        searchFocused = false
        searched = true
        searching = true
        photos = []
        selection = nil
        searchError = nil
        searchTask = Task {
            defer { searching = false }
            do {
                let candidates = try await TripCoverSearch.search(city)
                let loaded = await withTaskGroup(of: IndexedPhoto?.self) { group in
                    for (index, candidate) in candidates.enumerated() {
                        group.addTask {
                            guard let photo = try? await Photo(candidate: candidate) else { return nil }
                            return IndexedPhoto(index: index, photo: photo)
                        }
                    }
                    var results: [IndexedPhoto] = []
                    for await result in group {
                        if let result { results.append(result) }
                    }
                    return results.sorted { $0.index < $1.index }.map(\.photo)
                }
                try Task.checkCancellation()
                photos = loaded
                if !candidates.isEmpty && photos.isEmpty {
                    searchError = AppLocalization.text("Couldn’t load photos from Wikimedia Commons.")
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                searchError = AppLocalization.message(for: error)
            }
        }
    }

    private func saveSelection() {
        guard let photo = photos.first(where: { $0.id == selection }), !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await save(photo.candidate, photo.data)
                dismiss()
            } catch {
                saveError = AppLocalization.message(for: error)
            }
        }
    }

    private struct Photo: Identifiable, Sendable {
        let candidate: TripCoverCandidate
        let data: Data
        let preview: CGImage
        var id: Int { candidate.id }

        init(candidate: TripCoverCandidate) async throws {
            let data = try await TripCoverSearch.imageData(for: candidate)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 480,
                  ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
            self.candidate = candidate
            self.data = data
            self.preview = image
        }
    }

    private struct IndexedPhoto: Sendable {
        let index: Int
        let photo: Photo
    }
}
