import AVFoundation
import SwiftUI
import UIKit

enum CameraPreviewContent {
    case live(AVCaptureSession)
    case rendered(PreviewRenderer)
}

/// Photographer camera seam: the live adapter uses AVFoundation/Vision/CoreMotion; demo builds
/// substitute a labeled synthetic camera. Session code never sees AVCaptureSession directly.
@MainActor
protocol PhotographerCamera: AnyObject {
    var capabilities: CameraCapabilities? { get }
    var previewContent: CameraPreviewContent { get }
    var latestRoll: RollSample? { get }
    func start(previewSink: @escaping @Sendable (PreviewHeader, Data) -> Void,
               poseSink: @escaping @Sendable (PoseSample) -> Void,
               interruption: @escaping @Sendable (Bool) -> Void) async throws
    func stop()
    func capture(flash: Bool) async throws -> CapturedStill
    func setZoom(twoX: Bool) async -> Bool
    func setPoseSampling(_ enabled: Bool)
    func setPreviewStreaming(_ enabled: Bool)
    func newMediaEpoch()
    func focus(at devicePoint: CGPoint)
    /// People in the captured still's review derivative (already decoded once), normalized coordinates.
    func detectPeople(inReview data: Data, still: CapturedStill) async -> [PersonPose]
}

@MainActor
final class LivePhotographerCamera: PhotographerCamera {
    private let service = CaptureService()
    private let motion = MotionService()
    private var processor: FrameProcessor?
    private var epoch: UInt32 = 1
    /// Incremented by stop(); a start that resumes after a stop sees a different value and bails out.
    private var generation = 0
    private(set) var capabilities: CameraCapabilities?

    var previewContent: CameraPreviewContent { .live(service.session) }
    var latestRoll: RollSample? { motion.latest }

    func start(previewSink: @escaping @Sendable (PreviewHeader, Data) -> Void,
               poseSink: @escaping @Sendable (PoseSample) -> Void,
               interruption: @escaping @Sendable (Bool) -> Void) async throws {
        let gen = generation
        guard await CameraPermission.request() else { throw CameraError.notAuthorized }
        guard gen == generation else { throw CancellationError() }
        let caps = try await service.configure()
        guard gen == generation else { throw CancellationError() }
        capabilities = caps
        let motion = self.motion
        let processor = FrameProcessor(onPreview: previewSink, onPose: poseSink, rollProvider: { motion.latest })
        self.processor = processor
        // A restarted processor counts frames from zero again; a new epoch keeps the Subject from dropping them.
        newMediaEpoch()
        service.setFrameSink { buffer in processor.process(buffer) }
        service.setInterruptionHandler(interruption)
        service.start()
        motion.start()
    }

    func stop() {
        generation += 1
        service.setFrameSink(nil)
        service.stop()
        motion.stop()
    }

    func capture(flash: Bool) async throws -> CapturedStill { try await service.capturePhoto(flash: flash) }

    func setZoom(twoX: Bool) async -> Bool {
        let ok = await service.setZoom(twoX ? 2 : 1)
        if ok { newMediaEpoch() }
        return ok
    }

    func setPoseSampling(_ enabled: Bool) { processor?.update { $0.poseEnabled = enabled } }
    func setPreviewStreaming(_ enabled: Bool) { processor?.update { $0.previewEnabled = enabled } }

    func newMediaEpoch() {
        epoch &+= 1
        let e = epoch
        processor?.update { $0.mediaEpoch = e }
    }

    func focus(at devicePoint: CGPoint) { service.focus(at: devicePoint) }

    func detectPeople(inReview data: Data, still: CapturedStill) async -> [PersonPose] {
        await Self.detect(data)
    }

    @concurrent
    private static func detect(_ data: Data) async -> [PersonPose] {
        PoseDetector.detect(imageData: data)
    }
}
