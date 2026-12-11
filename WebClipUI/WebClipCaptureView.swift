import SwiftUI

/// The compact capture form shared by the app preview and the share extension.
struct WebClipCaptureView: View {
    @Binding var title: String
    let selectedText: String
    @Binding var sourceURL: String
    @Binding var comment: String
    let metadata: ShareCaptureMetadata
    var articleFormat: Binding<ArticleCaptureFormat>?
    var allowsArticle = true
    var error: String? = nil
    var saving = false
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("Save Selection", systemImage: "text.quote")
                .font(.title3.weight(.semibold))

            if let articleFormat {
                ArticleFormatPicker(selection: articleFormat, hasSelection: true, allowsArticle: allowsArticle)
            }

            VStack(alignment: .leading, spacing: 7) {
                Text("Page")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Page title", text: $title)
                    .shareCaptureField()
                    .accessibilityIdentifier("web-clip-title")
                TextField("Page URL", text: $sourceURL)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("web-clip-url")
            }

            metadata

            VStack(alignment: .leading, spacing: 7) {
                Text("Selected text")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(selectedText)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 116)
                .padding(12)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            }

            VStack(alignment: .leading, spacing: 7) {
                Text("Comment")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Optional", text: $comment, axis: .vertical)
                    .lineLimit(3...4)
                    .shareCaptureField()
                    .accessibilityIdentifier("web-clip-comment")
            }

            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Cancel", action: onCancel)
                    .buttonStyle(ShareCaptureButtonStyle())
                Spacer()
                Button("Save", action: onSave)
                    .buttonStyle(ShareCaptureButtonStyle(prominent: true))
                    .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || validURL == nil)
                    .accessibilityIdentifier("web-clip-save")
            }
            .disabled(saving)
        }
        .padding(22)
        .frame(maxWidth: 430)
    }

    private var validURL: URL? {
        guard let url = URL(string: sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }
}
