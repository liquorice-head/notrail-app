import NotesCore
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
typealias PlatformShareController = NSViewController
#else
import UIKit
typealias PlatformShareController = UIViewController
#endif

private enum ShareCaptureSize {
    case general, webClip, article, trip
}

final class ShareViewController: PlatformShareController {
    override func loadView() {
        #if os(macOS)
        let captureHeight: CGFloat = 390
        let clipHeight: CGFloat = 620
        let articleHeight: CGFloat = 720
        let tripHeight: CGFloat = 620
        #else
        let captureHeight: CGFloat = 480
        let clipHeight: CGFloat = traitCollection.userInterfaceIdiom == .pad ? 690 : 620
        let articleHeight: CGFloat = traitCollection.userInterfaceIdiom == .pad ? 790 : 620
        let tripHeight: CGFloat = traitCollection.userInterfaceIdiom == .pad ? 680 : 620
        #endif
        let size = CGSize(width: 380, height: captureHeight)
        let content = ShareCaptureView(
            input: { [weak self] in self?.extensionContext?.inputItems as? [NSExtensionItem] ?? [] },
            finish: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) },
            cancel: { [weak self] in self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled)) },
            resize: { [weak self] mode in
                let height = switch mode {
                case .general: captureHeight
                case .webClip: clipHeight
                case .article: articleHeight
                case .trip: tripHeight
                }
                let size = CGSize(width: 380, height: height)
                self?.preferredContentSize = size
                #if os(macOS)
                self?.view.frame.size = size
                #endif
            }
        )
        #if os(macOS)
        let host = NSHostingView(rootView: content.frame(width: size.width))
        host.frame.size = size
        view = host
        #else
        view = UIView()
        let host = UIHostingController(rootView: content)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        #endif
        preferredContentSize = size
    }
}

private struct ShareCaptureView: View {
    private enum ArticleState {
        case idle, loading, ready(CapturedArticle), failed
    }

    let input: () -> [NSExtensionItem]
    let finish: () -> Void
    let cancel: () -> Void
    let resize: (ShareCaptureSize) -> Void
    @State private var temporary = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    @State private var content: SharedContent?
    @State private var title = ""
    @State private var sourceURL = ""
    @State private var comment = ""
    @State private var tags: [String] = []
    @State private var tagInput = ""
    @State private var folderID: UUID?
    @State private var destinations: [ShareCaptureMetadata.Destination] = []
    @State private var defaultFolderID: UUID?
    @State private var error: String?
    @State private var saving = false
    @State private var format: ArticleCaptureFormat = .link
    @State private var articleState: ArticleState = .idle
    @State private var articleTitle = ""
    @State private var trips: [ShareInbox.TripOption] = []
    @State private var tripDraft = TripShareDraft()
    @State private var tripCaptureID = UUID()

    private var captureSize: ShareCaptureSize {
        if format == .trip { return .trip }
        if format == .article { return .article }
        return content?.webClip == nil ? .general : .webClip
    }

    private var canSave: Bool {
        guard content != nil, !saving else { return false }
        if format == .link { return true }
        if format == .article, case .ready = articleState { return true }
        return false
    }

    private var metadata: ShareCaptureMetadata {
        ShareCaptureMetadata(tags: $tags, tagInput: $tagInput, folderID: $folderID,
                             destinations: destinations, defaultFolderID: defaultFolderID)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if format == .trip, let content {
                TripShareCaptureView(draft: $tripDraft, format: $format, trips: trips,
                                     hasSelection: content.webClip != nil, allowsArticle: content.articleURL != nil,
                                     links: content.tripLinks, attachments: content.files.map(\.attachment),
                                     text: content.tripText, error: error, saving: saving,
                                     onCancel: { removeTemporary(); cancel() },
                                     onSave: { Task { await saveTrip() } })
            } else if format == .link, let content, let webClip = content.webClip {
                ScrollView {
                    WebClipCaptureView(title: $title, selectedText: webClip.selectedText,
                                       sourceURL: $sourceURL, comment: $comment, metadata: metadata,
                                       articleFormat: $format, allowsArticle: content.articleURL != nil,
                                       error: error, saving: saving,
                                       onCancel: { removeTemporary(); cancel() },
                                       onSave: { Task { await save() } })
                        .frame(maxWidth: .infinity)
                }
                .background(.background)
            } else {
                generalCapture
            }
        }
        .task {
            guard content == nil, error == nil else { return }
            do {
                let loaded = try await SharedContent.load(input(), into: temporary)
                if let catalog = try? ShareInbox.shared()?.readCatalog() {
                    trips = catalog.trips
                    let today = Trip.dateKey(for: .now)
                    let preferred = trips.first { $0.startDate <= today && today <= $0.endDate }
                        ?? trips.first { today < $0.startDate } ?? trips.last
                    tripDraft.selection = preferred.map { .existing($0.id) } ?? .new
                    defaultFolderID = catalog.effectiveDefaultFolderID
                    let inboxID = catalog.inboxID
                    let inboxTitle = String(localized: "Inbox")
                    destinations = catalog.paths.compactMap { path in
                        guard let folder = path.last else { return nil }
                        let title = path.map { item in
                            item.isInbox == true || item.id == inboxID ? inboxTitle : item.name
                        }.joined(separator: " / ")
                        return ShareCaptureMetadata.Destination(id: folder.id, title: title)
                    }
                }
                content = loaded
                resize(captureSize)
                title = loaded.webClip?.title ?? loaded.title
                tripDraft.title = loaded.tripTitle
                sourceURL = loaded.webClip?.sourceURL.absoluteString ?? ""
            } catch is CancellationError {
                removeTemporary()
            } catch {
                removeTemporary()
                self.error = String(localized: "Could not read the shared items.")
            }
        }
        .task(id: format) { await loadArticleIfNeeded() }
        .onChange(of: format) { _, _ in
            error = nil
            resize(captureSize)
        }
        .onDisappear { if !saving { removeTemporary() } }
    }

    private var generalCapture: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("New Note").font(.title3.weight(.semibold))
                .padding(.bottom, 15)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let content {
                        ArticleFormatPicker(selection: $format, hasSelection: content.webClip != nil,
                                            hasLink: !content.tripLinks.isEmpty, allowsArticle: content.articleURL != nil)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Title").font(.caption).foregroundStyle(.secondary)
                            TextField("Title", text: format == .article ? $articleTitle : $title)
                                .shareCaptureField()
                                .accessibilityIdentifier("share-note-title")
                        }
                        metadata
                        if format == .article {
                            articlePreview
                        } else if !content.preview.isEmpty {
                            Text(content.preview).font(.callout)
                        }
                        if format == .link, !content.files.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Attachments").font(.caption).foregroundStyle(.secondary)
                                ForEach(content.files, id: \.attachment.id) { file in
                                    let image = UTType(file.attachment.type)?.conforms(to: .image) == true
                                    Label(file.attachment.name, systemImage: image ? "photo" : "doc")
                                        .font(.callout)
                                }
                            }
                        }
                        if content.skipped > 0 {
                            Text("Items that could not be read: \(content.skipped)")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else if error == nil {
                        ProgressView("Loading…")
                    }
                    if let error {
                        Text(error).font(.callout).foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Cancel", role: .cancel) {
                    removeTemporary()
                    cancel()
                }
                .buttonStyle(ShareCaptureButtonStyle())
                Spacer()
                Button("Save") { Task { await save() } }
                    .buttonStyle(ShareCaptureButtonStyle(prominent: true))
                    .accessibilityIdentifier("share-save")
                    .disabled(!canSave)
            }
            .disabled(saving)
            .padding(.top, 12)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
    }

    @ViewBuilder private var articlePreview: some View {
        switch articleState {
        case .idle, .loading:
            ProgressView("Loading article…")
                .frame(maxWidth: .infinity, minHeight: 80)
                .accessibilityIdentifier("share-article-loading")
        case .ready(let article):
            ArticlePreview(article: article)
        case .failed:
            Text("Couldn’t read this page as an article. You can still save the link.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("share-article-error")
        }
    }

    private func loadArticleIfNeeded() async {
        guard format == .article, let content, let url = content.articleURL else { return }
        if case .ready = articleState { return }
        articleState = .loading
        let staging = temporary.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        do {
            let article = try await ArticleCapture.load(url: url, safariArticle: content.articleJSON, into: staging)
            try Task.checkCancellation()
            if articleTitle.isEmpty { articleTitle = article.title }
            articleState = .ready(article)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            if !Task.isCancelled { articleState = .failed }
        }
    }

    private func save() async {
        guard let content, canSave else { return }
        guard let inbox = ShareInbox.shared() else {
            error = String(localized: "Cannot access Notrail’s shared folder.")
            return
        }
        saving = true
        error = nil
        let title = title
        let comment = comment
        let sourceURL = sourceURL
        let folderID = folderID
        let tags = NoteTag.adding(tagInput, to: tags, catalog: [])
        do {
            let titleAndBody: (title: String, body: String)
            let files: [ShareInbox.File]
            if format == .article, case .ready(let article) = articleState {
                let heading = articleTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                titleAndBody = (heading.isEmpty ? article.title : heading,
                                article.noteBody(sourceLabel: String(localized: "Source")))
                files = article.files
            } else if let webClip = content.webClip {
                guard let url = URL(string: sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
                    saving = false
                    error = String(localized: "Enter a page URL beginning with https:// or http://.")
                    return
                }
                let note = WebClipNote.make(pageTitle: title, selectedText: webClip.selectedText,
                                            sourceURL: url, comment: comment,
                                            sourceLabel: String(localized: "Source"),
                                            commentLabel: String(localized: "Comment"))
                titleAndBody = (note.title, note.body)
                files = content.files
            } else {
                titleAndBody = (title, content.body)
                files = content.files
            }
            try await Task.detached(priority: .userInitiated) {
                try inbox.enqueue(title: titleAndBody.title, body: titleAndBody.body,
                                  files: files, folderID: folderID, tags: tags)
            }.value
            removeTemporary()
            finish()
        } catch {
            saving = false
            self.error = String(localized: "Could not save the note.")
        }
    }

    private func saveTrip() async {
        guard let content, !saving, let destination = tripDraft.destination,
              let placement = tripDraft.place(in: trips, files: content.files.map(\.attachment)) else { return }
        let title = tripDraft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let isBooking: Bool
        if case .booking = placement { isBooking = true } else { isBooking = false }
        guard isBooking || !title.isEmpty else { return }
        guard let inbox = ShareInbox.shared() else {
            error = String(localized: "Cannot access Notrail’s shared folder.")
            return
        }
        let captureID = tripCaptureID
        let links = content.tripLinks
        saving = true
        error = nil
        do {
            let coordinate: Trip.Coordinate?
            if !isBooking, let sharedMap = links.first(where: TripMapShareLink.needsLookup) {
                coordinate = await TripMapShareLink.coordinate(from: sharedMap)
            } else {
                coordinate = nil
            }
            try await Task.detached(priority: .userInitiated) {
                try inbox.enqueueTrip(id: captureID, title: title, text: content.tripText, links: links,
                                      destination: destination, files: content.files, resolvedCoordinate: coordinate,
                                      placement: placement)
            }.value
            removeTemporary()
            finish()
        } catch {
            saving = false
            self.error = String(localized: "Could not add to the trip.")
        }
    }

    private func removeTemporary() {
        try? FileManager.default.removeItem(at: temporary)
    }
}
