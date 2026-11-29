#if DIRECTOR_DEMO
import Foundation
import UIKit

/// Labeled synthetic Photographer camera for demo builds. Pose evidence is analytic, never shown in live mode.
@MainActor
final class DemoPhotographerCamera: PhotographerCamera {
    var pose = DemoCameraPose(k: 1, shift: .zero, roll: radians(-4))
    let renderer = PreviewRenderer()
    private(set) var capabilities: CameraCapabilities? = CameraCapabilities(hasFlash: true, supportsTwoX: true, configurationID: DemoScenario.cameraConfiguration)
    private var timer: Task<Void, Never>?
    private var poseSampling = false
    private var streaming = true
    private var epoch: UInt32 = 1
    private var frameID: UInt64 = 0
    var onTick: (() -> Void)?

    var previewContent: CameraPreviewContent { .rendered(renderer) }
    var latestRoll: RollSample? { RollSample(roll: pose.roll, time: ProcessInfo.processInfo.systemUptime) }

    func start(previewSink: @escaping @Sendable (PreviewHeader, Data) -> Void, poseSink: @escaping @Sendable (PoseSample) -> Void,
               interruption: @escaping @Sendable (Bool) -> Void) async throws {
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.onTick?()
                let pose = self.pose
                let time = ProcessInfo.processInfo.systemUptime
                if let jpeg = await Self.renderPreview(pose) {
                    self.frameID += 1
                    let header = PreviewHeader(mediaEpoch: self.epoch, frameID: self.frameID, captureTime: time, width: 540, height: 720)
                    self.renderer.enqueue(header: header, jpeg: jpeg)
                    if self.streaming { previewSink(header, jpeg) }
                }
                if self.poseSampling {
                    let now = ProcessInfo.processInfo.systemUptime
                    poseSink(PoseSample(time: now, persons: [DemoArt.person(for: pose)], roll: RollSample(roll: pose.roll, time: now)))
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    @concurrent
    private static func renderPreview(_ pose: DemoCameraPose) async -> Data? {
        DemoArt.jpeg(pose: pose, width: 540, quality: 0.6)
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func capture(flash: Bool) async throws -> CapturedStill {
        let pose = self.pose
        guard let data = await Self.renderStill(pose) else { throw CameraError.captureFailed }
        return CapturedStill(data: data, uti: "public.jpeg", width: 1500, height: 2000)
    }

    @concurrent
    private static func renderStill(_ pose: DemoCameraPose) async -> Data? {
        DemoArt.jpeg(pose: pose, width: 1500, quality: 0.85)
    }

    func setZoom(twoX: Bool) async -> Bool {
        pose.k *= twoX ? 2 : 0.5
        newMediaEpoch()
        return true
    }

    func setPoseSampling(_ enabled: Bool) { poseSampling = enabled }
    func setPreviewStreaming(_ enabled: Bool) { streaming = enabled }
    func newMediaEpoch() { epoch &+= 1 }
    func focus(at devicePoint: CGPoint) {}

    func detectPeople(inReview data: Data, still: CapturedStill) async -> [PersonPose] { [DemoArt.person(for: pose)] }

    /// Simulated person following the current cue: eases one requested dimension toward its target.
    func follow(_ snapshot: GuidanceSnapshot?, instruction: Instruction?, referencePose: DemoCameraPose?) {
        guard let instruction, let ref = referencePose, let snapshot, !snapshot.allMatched else { return }
        let rate = 0.12
        switch snapshot.activeDimension {
        case .distance?:
            let target = ref.k * instruction.targetScale
            pose.k += (target - pose.k) * rate
        case .aim?:
            // Move the subject's anchor toward the roll-compensated aim target (canonical 750×1000 space).
            let scaleToCanonical = DemoArt.canonical.width / instruction.imageSize.width
            let remaining = instruction.dimensions.contains(.rotate) ? wrapAngle(instruction.targetRoll - pose.roll) : 0
            let aimNow = instruction.imageSize.center + (instruction.targetAnchor - instruction.imageSize.center).rotated(by: remaining)
            let target = aimNow * scaleToCanonical
            let current = DemoArt.transform(DemoArt.shoulderMid, pose: pose)
            pose.shift = pose.shift + (target - current) * rate
        case .rotate?:
            pose.roll += wrapAngle(instruction.targetRoll - pose.roll) * rate
        case nil:
            break
        }
    }
}
#endif
