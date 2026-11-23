import Foundation
import Photos
import SwiftUI
import UIKit

enum PhotoWriteError: Error { case notAuthorized, failed }

/// Add-only PhotoKit export of camera-produced originals (§15).
enum PhotoLibraryWriter {
    static func authorize() async -> Bool {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited: return true
        case .notDetermined:
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            return status == .authorized || status == .limited
        default: return false
        }
    }

    static var isDenied: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return status == .denied || status == .restricted
    }

    /// Adds the original file. Returns the created local identifier when PhotoKit provides one.
    static func save(fileURL: URL) async throws -> String? {
        guard await authorize() else { throw PhotoWriteError.notAuthorized }
        let box = IdentifierBox()
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            request.addResource(with: .photo, fileURL: fileURL, options: options)
            box.value = request.placeholderForCreatedAsset?.localIdentifier
        }
        return box.value
    }

    private final class IdentifierBox: @unchecked Sendable {
        // Written once inside the PhotoKit change block before `performChanges` returns.
        var value: String?
    }
}

/// System share sheet for file-backed originals; temporary copies are removed on completion.
struct ShareSheet: UIViewControllerRepresentable {
    var items: [URL]
    var onComplete: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            let parent = items.first?.deletingLastPathComponent()
            if let parent { try? FileManager.default.removeItem(at: parent) }
            onComplete(completed)
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

enum SystemSettings {
    @MainActor static func open() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}
