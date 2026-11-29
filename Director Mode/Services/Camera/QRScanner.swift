import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Join-only QR scanner. It owns its own capture session and must be stopped before the
/// Photographer camera starts (§7.3); the two are never running together.
final class QRScanner: NSObject, @unchecked Sendable, AVCaptureMetadataOutputObjectsDelegate {
    // Session configuration happens on `queue`; metadata callbacks arrive on the main queue.
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "director.scanner")
    private let output = AVCaptureMetadataOutput()
    private var configured = false
    @MainActor var onCode: ((String) -> Void)?
    @MainActor private var lastCode: (String, Date)?
    @MainActor var isPaused = false

    func start() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    if !configured {
                        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { throw CameraError.unavailable }
                        let input = try AVCaptureDeviceInput(device: device)
                        session.beginConfiguration()
                        guard session.canAddInput(input), session.canAddOutput(output) else {
                            session.commitConfiguration()
                            throw CameraError.configurationFailed
                        }
                        session.addInput(input)
                        session.addOutput(output)
                        output.metadataObjectTypes = [.qr]
                        session.commitConfiguration()
                        configured = true
                    }
                    output.setMetadataObjectsDelegate(self, queue: .main)
                    if !session.isRunning { session.startRunning() }
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                // Detach first so no late detection reaches the app after the camera is released.
                output.setMetadataObjectsDelegate(nil, queue: nil)
                if session.isRunning { session.stopRunning() }
                cont.resume()
            }
        }
    }

    func setRegionOfInterest(_ rect: CGRect) {
        queue.async { [self] in output.rectOfInterest = rect }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        let values = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
        guard !values.isEmpty else { return }
        // The requested delegate queue is not guaranteed: on Mac ("Designed for iPhone") a late callback
        // can arrive on the detector thread while the session stops. Always hop explicitly.
        Task { @MainActor [weak self] in self?.deliver(values) }
    }

    @MainActor private func deliver(_ values: [String]) {
        guard !isPaused else { return }
        for value in values {
            guard value.utf8.count <= 4096 else { continue }
            if let last = lastCode, last.0 == value, Date().timeIntervalSince(last.1) < 2 { continue }
            lastCode = (value, Date())
            onCode?(value)
        }
    }
}

struct QRScannerView: UIViewRepresentable {
    let scanner: QRScanner

    final class ScannerUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var scanner: QRScanner?

        override func layoutSubviews() {
            super.layoutSubviews()
            // The connection only exists once the scanner session has its input; rotate it whenever it appears.
            if let c = previewLayer.connection, c.isVideoRotationAngleSupported(90), c.videoRotationAngle != 90 { c.videoRotationAngle = 90 }
            // Restrict decoding to the visible guide square.
            let side = min(bounds.width, bounds.height) * 0.7
            let guide = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
            let roi = previewLayer.metadataOutputRectConverted(fromLayerRect: guide)
            if roi.width > 0 { scanner?.setRegionOfInterest(roi) }
        }
    }

    func makeUIView(context: Context) -> ScannerUIView {
        let view = ScannerUIView()
        view.previewLayer.session = scanner.session
        view.previewLayer.videoGravity = .resizeAspectFill
        if let c = view.previewLayer.connection, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        view.scanner = scanner
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ view: ScannerUIView, context: Context) { view.setNeedsLayout() }
}

enum QRCodeImage {
    static func make(_ string: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let context = CIContext()
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
