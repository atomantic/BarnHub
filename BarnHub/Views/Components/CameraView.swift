#if os(iOS)
import ImageIO
import SwiftUI
import UIKit

/// A camera picture as captured: sensor-oriented pixels plus the rotation to apply.
struct CapturedPhoto {
    let image: CGImage
    let orientation: CGImagePropertyOrientation
}

struct CameraView: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onCapture: (CapturedPhoto) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraView
        init(_ parent: CameraView) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            // Hand over the decoded image; callers downsample and encode it once,
            // off the main actor.
            if let image = info[.originalImage] as? UIImage, let cgImage = image.cgImage {
                parent.onCapture(CapturedPhoto(image: cgImage, orientation: CGImagePropertyOrientation(image.imageOrientation)))
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
#endif
