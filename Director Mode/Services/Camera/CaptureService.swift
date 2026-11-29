import AVFoundation
import SwiftUI
import Synchronization
import UIKit

struct CameraCapabilities: Sendable, Equatable {
    var hasFlash: Bool
    var supportsTwoX: Bool
    var configurationID: CameraConfigurationID
}

enum CameraError: Error, Equatable {
    case unavailable
    case notAuthorized
    case captureFailed
    case configurationFailed
}

enum CameraPermission {
    static func request() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    static var isDeniedOrRestricted: Bool {
        let s = AVCaptureDevice.authorizationStatus(for: .video)
        return s == .denied || s == .restricted
    }
}

struct CapturedStill: Sendable {
    var data: Data
    var uti: String
    var width: Int
    var height: Int
}

/// Owns the single Photographer AVCaptureSession (§12.1).
///
/// Ownership: session configuration runs only on `queue`; delegate callbacks touch only the
/// `Mutex`-protected continuation table and frame sink. This narrow bridge is why the type is
/// `@unchecked Sendable`.
final class CaptureService: NSObject, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "director.camera.session")
    private let videoQueue = DispatchQueue(label: "director.camera.video", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private var capabilities: CameraCapabilities?
    private struct PendingCapture {
        var continuation: CheckedContinuation<CapturedStill, Error>
        var uti: String
    }
    private let pending = Mutex<[Int64: PendingCapture]>([:])
    /// Whether the app wants the session running; used to recover after a media-services reset.
    private var shouldRun = false
    private let frameSink = Mutex<(@Sendable (CMSampleBuffer) -> Void)?>(nil)
    private let interruptionHandler = Mutex<(@Sendable (Bool) -> Void)?>(nil)
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        let center = NotificationCenter.default
        // "Paused" follows the session's actual running state, so it always clears when the camera runs again.
        observers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] _ in
            self?.interruptionHandler.withLock { $0 }?(true)
        })
        observers.append(center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
            self?.interruptionHandler.withLock { $0 }?(false)
        })
        observers.append(center.addObserver(forName: AVCaptureSession.didStartRunningNotification, object: session, queue: nil) { [weak self] _ in
            self?.interruptionHandler.withLock { $0 }?(false)
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
            guard let self else { return }
            self.interruptionHandler.withLock { $0 }?(true)
            // Restart after a media-services reset (or any runtime stop) if the app still wants the camera.
            _ = note
            self.queue.async { [self] in
                if self.shouldRun, !self.session.isRunning { self.session.startRunning() }
            }
        })
        observers.append(center.addObserver(forName: AVCaptureDevice.subjectAreaDidChangeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.resetFocus()
        })
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func setFrameSink(_ sink: (@Sendable (CMSampleBuffer) -> Void)?) { frameSink.withLock { $0 = sink } }
    func setInterruptionHandler(_ handler: (@Sendable (Bool) -> Void)?) { interruptionHandler.withLock { $0 = handler } }

    func configure() async throws -> CameraCapabilities {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<CameraCapabilities, Error>) in
            queue.async { [self] in
                do { cont.resume(returning: try configureOnQueue()) } catch { cont.resume(throwing: error) }
            }
        }
    }

    private func configureOnQueue() throws -> CameraCapabilities {
        if let capabilities { return capabilities }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { throw CameraError.notAuthorized }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { throw CameraError.unavailable }
        session.beginConfiguration()
        var committed = false
        defer { if !committed { session.commitConfiguration() } }
        // The photo preset gives video frames and stills the same 4:3 field of view (canonical aperture).
        session.sessionPreset = .photo
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input), session.canAddOutput(photoOutput), session.canAddOutput(videoOutput) else {
            throw CameraError.configurationFailed
        }
        session.addInput(input)
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .balanced
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        session.addOutput(videoOutput)
        for connection in [photoOutput.connection(with: .video), videoOutput.connection(with: .video)].compactMap({ $0 }) {
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            // No stabilization or horizon leveling: it would hide the roll error the Rotate cue corrects.
            if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .off }
        }
        session.commitConfiguration()
        committed = true
        self.device = device
        if (try? device.lockForConfiguration()) != nil {
            device.isSubjectAreaChangeMonitoringEnabled = true
            device.unlockForConfiguration()
        }
        // Read capabilities after the preset is committed so activeFormat is the final one.
        let caps = CameraCapabilities(
            hasFlash: device.hasFlash && photoOutput.supportedFlashModes.contains(.on),
            supportsTwoX: device.activeFormat.videoMaxZoomFactor >= 2,
            configurationID: CameraConfigurationID()
        )
        capabilities = caps
        return caps
    }

    func start() {
        queue.async { [self] in
            shouldRun = true
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in
            shouldRun = false
            if session.isRunning { session.stopRunning() }
            // A capture that never reported back must not keep the shutter busy forever.
            let leftovers = pending.withLock { p -> [PendingCapture] in defer { p = [:] }; return Array(p.values) }
            leftovers.forEach { $0.continuation.resume(throwing: CameraError.captureFailed) }
        }
    }

    /// Zoom changes invalidate the measurement baseline; callers gate them by session phase.
    func setZoom(_ factor: CGFloat) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            queue.async { [self] in
                guard let device, (try? device.lockForConfiguration()) != nil else { cont.resume(returning: false); return }
                device.videoZoomFactor = min(max(1, factor), device.activeFormat.videoMaxZoomFactor)
                device.unlockForConfiguration()
                cont.resume(returning: true)
            }
        }
    }

    /// Tap to focus/expose at a device-space point of interest (0...1). Continuous modes keep tracking
    /// the scene as the Photographer moves; a large scene change returns to the centre (AVCam pattern).
    func focus(at devicePoint: CGPoint) {
        queue.async { [self] in setFocus(devicePoint) }
    }

    private func resetFocus() {
        queue.async { [self] in setFocus(CGPoint(x: 0.5, y: 0.5)) }
    }

    private func setFocus(_ point: CGPoint) {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.continuousAutoFocus) {
            device.focusPointOfInterest = point
            device.focusMode = .continuousAutoFocus
        }
        if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposurePointOfInterest = point
            device.exposureMode = .continuousAutoExposure
        }
        device.unlockForConfiguration()
    }

    func capturePhoto(flash: Bool) async throws -> CapturedStill {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<CapturedStill, Error>) in
            queue.async { [self] in
                guard session.isRunning else { cont.resume(throwing: CameraError.captureFailed); return }
                let useHEVC = photoOutput.availablePhotoCodecTypes.contains(.hevc)
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: useHEVC ? AVVideoCodecType.hevc : AVVideoCodecType.jpeg])
                if photoOutput.supportedFlashModes.contains(.on) { settings.flashMode = flash ? .on : .off }
                pending.withLock { $0[settings.uniqueID] = PendingCapture(continuation: cont, uti: useHEVC ? "public.heic" : "public.jpeg") }
                photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }
}

extension CaptureService: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let id = photo.resolvedSettings.uniqueID
        guard let entry = pending.withLock({ $0.removeValue(forKey: id) }) else { return }
        if let error { entry.continuation.resume(throwing: error); return }
        guard let data = photo.fileDataRepresentation() else { entry.continuation.resume(throwing: CameraError.captureFailed); return }
        let dims = photo.resolvedSettings.photoDimensions
        // Rotation 90 makes the stored still portrait; report upright dimensions. The type is the codec we asked for.
        let w = Int(min(dims.width, dims.height)), h = Int(max(dims.width, dims.height))
        entry.continuation.resume(returning: CapturedStill(data: data, uti: entry.uti, width: w, height: h))
    }

    /// Some failures are only reported here; resume anything still waiting so capture never hangs.
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        guard let entry = pending.withLock({ $0.removeValue(forKey: resolvedSettings.uniqueID) }) else { return }
        entry.continuation.resume(throwing: error ?? CameraError.captureFailed)
    }
}

extension CaptureService: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frameSink.withLock { $0 }?(sampleBuffer)
    }
}

/// UIKit bridge for the local preview layer; the SwiftUI frame is already 3:4.
struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    var onTap: ((CGPoint) -> Void)?

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onTap: ((CGPoint) -> Void)?

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            let p = gesture.location(in: self)
            onTap?(previewLayer.captureDevicePointConverted(fromLayerPoint: p))
        }
    }

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        if let connection = view.previewLayer.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        view.backgroundColor = .black
        let tap = UITapGestureRecognizer(target: view, action: #selector(PreviewUIView.handleTap(_:)))
        view.addGestureRecognizer(tap)
        view.onTap = onTap
        return view
    }

    func updateUIView(_ view: PreviewUIView, context: Context) {
        view.onTap = onTap
        if let connection = view.previewLayer.connection, connection.isVideoRotationAngleSupported(90), connection.videoRotationAngle != 90 {
            connection.videoRotationAngle = 90
        }
    }
}
