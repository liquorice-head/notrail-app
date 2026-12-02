import SwiftUI

enum ArticleCaptureFormat: Equatable {
    case link, article
}

struct ArticleFormatPicker: View {
    @Binding var selection: ArticleCaptureFormat
    var hasSelection = false

    var body: some View {
        HStack(spacing: 4) {
            formatButton(.link, title: hasSelection ? "Selection" : "Link", identifier: "share-capture-link")
            formatButton(.article, title: "Article", identifier: "share-capture-article")
        }
        .padding(3)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
    }

    private func formatButton(_ format: ArticleCaptureFormat, title: LocalizedStringKey, identifier: String) -> some View {
        let selected = selection == format
        return Button {
            selection = format
        } label: {
            Text(title)
                .font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(selected ? Color.accentColor.opacity(0.12) : Color.clear,
                            in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}
