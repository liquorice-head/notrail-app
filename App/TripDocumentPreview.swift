import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import QuickLookUI
#else
import QuickLook
#endif

struct TripDocumentPreview: View {
    let url: URL
    var type: UTType?

    var body: some View {
        let resolved = TripDocumentImport.contentType(of: url, declaredType: type)
        if resolved?.conforms(to: .pdf) == true {
            TripPDFPreview(url: url)
        } else if canPreview(resolved) {
            TripQuickLookPreview(url: url)
        } else {
            ContentUnavailableView {
                Label("File preview unavailable", systemImage: "doc")
            } description: {
                EmptyView()
            } actions: {
                ShareLink(item: url)
            }
        }
    }

    private func canPreview(_ resolved: UTType?) -> Bool {
        #if os(macOS)
        guard let resolved else { return false }
        return !resolved.isDynamic && resolved != .data && resolved != .item
        #else
        return QLPreviewController.canPreview(url as NSURL)
        #endif
    }
}

#if os(macOS)
private struct TripQuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let preview = QLPreviewView(frame: .zero, style: .normal) else { return NSView() }
        preview.previewItem = url as NSURL
        return preview
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let preview = view as? QLPreviewView, preview.previewItem?.previewItemURL != url else { return }
        preview.previewItem = url as NSURL
    }
}
#else
private struct TripQuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        controller.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}
#endif
