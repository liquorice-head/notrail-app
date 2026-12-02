#if os(iOS)
import AVFoundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@Observable @MainActor
final class NoteCamera {
    struct Session: Identifiable {
        let id = UUID()
        let noteID: UUID
    }

    enum Failure: Error {
        case unavailable, denied, restricted, encoding

        var message: LocalizedStringResource {
            switch self {
            case .unavailable: "The camera is unavailable on this device."
            case .denied: "Allow Notrail to access the camera in Settings to attach photos to your notes."
            case .restricted: "Camera access is restricted on this device."
            case .encoding: "Could not save the photo. Please take another photo."
            }
        }
    }

    var session: Session?
    var failure: Failure?
    var capture: (noteID: UUID, result: Result<Data, Failure>)?
    private var requestID: UUID?
    private let authorizationStatus: () -> AVAuthorizationStatus
    private let cameraAvailable: () -> Bool
    private let requestAccess: () async -> Bool

    init(authorizationStatus: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .video) },
         cameraAvailable: @escaping () -> Bool = { UIImagePickerController.isSourceTypeAvailable(.camera) },
         requestAccess: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .video) }) {
        self.authorizationStatus = authorizationStatus
        self.cameraAvailable = cameraAvailable
        self.requestAccess = requestAccess
    }

    func open(for noteID: UUID) async {
        guard requestID == nil, session == nil else { return }
        let request = UUID()
        requestID = request
        defer { if requestID == request { requestID = nil } }
        let status = authorizationStatus()
        if status == .denied { failure = .denied; return }
        if status == .restricted { failure = .restricted; return }
        guard cameraAvailable() else { failure = .unavailable; return }
        let authorized: Bool
        if status == .authorized { authorized = true }
        else { authorized = await requestAccess() }
        guard requestID == request else { return }
        guard authorized else { failure = .denied; return }
        // Availability can change while the permission prompt is open.
        guard cameraAvailable() else { failure = .unavailable; return }
        session = Session(noteID: noteID)
    }

    func cancel() {
        requestID = nil
        session = nil
        failure = nil
        capture = nil
    }

    func cancelPendingRequest() { requestID = nil }

    func finishCapture(in library: LibraryModel) async {
        guard let capture else { return }
        self.capture = nil
        switch capture.result {
        case .success(let data): await library.attach([.image(data, .jpeg)], to: capture.noteID)
        case .failure(let error): failure = error
        }
    }
}

/// The system camera provides capture, retake, confirmation, and cancellation.
struct NoteCameraPicker: UIViewControllerRepresentable {
    let completion: (Result<Data, NoteCamera.Failure>?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let completion: (Result<Data, NoteCamera.Failure>?) -> Void
        init(completion: @escaping (Result<Data, NoteCamera.Failure>?) -> Void) { self.completion = completion }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard let image = info[.originalImage] as? UIImage,
                  let data = image.jpegData(compressionQuality: 0.9) else {
                completion(.failure(.encoding))
                return
            }
            completion(.success(data))
        }
    }
}

struct NoteCameraPresentation: ViewModifier {
    @Bindable var camera: NoteCamera
    let library: LibraryModel

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $camera.session, onDismiss: {
                Task { await camera.finishCapture(in: library) }
            }) { session in
                NoteCameraPicker { result in
                    if let result { camera.capture = (session.noteID, result) }
                    camera.session = nil
                }
                .ignoresSafeArea()
            }
            .alert("Camera", isPresented: Binding(get: { camera.failure != nil }, set: { if !$0 { camera.failure = nil } })) {
                if camera.failure == .denied {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                Button("OK", role: .cancel) { camera.failure = nil }
            } message: {
                Text(camera.failure.map { AppLocalization.text($0.message) } ?? "")
            }
    }

}
#endif
