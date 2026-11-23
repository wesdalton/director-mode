#if DIRECTOR_DEMO
import Foundation

/// Scripted participant used by the demo partner, demo autoplay and the two-simulator live smoke test.
/// Subject script: delete Shot 1, keep Shot 2 and send the hi-fi frame, keep later shots, end after three kept.
/// Photographer script: shoot when ready, follow cues with the synthetic camera, shoot once matched.
@MainActor
final class ScriptedDriver {
    private var phaseSince: (CaptureCyclePhase, Date)?
    private var matchedSince: Date?
    private var referencePoses: [ShotID: DemoCameraPose] = [:]
    private var lastCapturePose: DemoCameraPose?
    var dismissesTeaching = true

    func noteCapture(_ camera: DemoPhotographerCamera?) {
        if let camera { lastCapturePose = camera.pose }
    }

    var lastCapturedPersons: [PersonPose] {
        lastCapturePose.map { [DemoArt.person(for: $0)] } ?? []
    }

    /// Simulated Photographer movement toward the current cue.
    func follow(_ photographer: SessionController, camera: DemoPhotographerCamera?) {
        guard let camera else { return }
        if let last = photographer.state.shots.last, referencePoses[last.id] == nil, let pose = lastCapturePose {
            referencePoses[last.id] = pose
        }
        if let instruction = photographer.state.activeInstruction {
            camera.follow(photographer.guidance, instruction: instruction, referencePose: referencePoses[instruction.referenceShotID])
        }
    }

    func tick(_ controller: SessionController, camera: DemoPhotographerCamera?) {
        if controller.localRole == .photographer { follow(controller, camera: camera) }
        guard controller.state.lifecycle == .active, !controller.localPendingEnd else { return }
        let phase = controller.state.phase
        if phaseSince?.0 != phase { phaseSince = (phase, Date()) }
        let elapsed = Date().timeIntervalSince(phaseSince?.1 ?? Date())
        if dismissesTeaching, controller.showTeaching, elapsed > 2 { controller.dismissTeaching() }
        if controller.localRole == .photographer {
            drivePhotographer(controller, camera: camera, phase: phase, elapsed: elapsed)
        } else {
            driveSubject(controller, phase: phase, elapsed: elapsed)
        }
    }

    private func drivePhotographer(_ photographer: SessionController, camera: DemoPhotographerCamera?, phase: CaptureCyclePhase, elapsed: Double) {
        switch phase {
        case .ready where elapsed > 2.5 && photographer.canCapture:
            capture(photographer, camera: camera)
        case .guiding:
            if photographer.guidance?.allMatched == true {
                if matchedSince == nil { matchedSince = Date() }
                if Date().timeIntervalSince(matchedSince!) > 1.5, photographer.canCapture { capture(photographer, camera: camera) }
            } else {
                matchedSince = nil
            }
        default:
            break
        }
    }

    private func capture(_ controller: SessionController, camera: DemoPhotographerCamera?) {
        matchedSince = nil
        noteCapture(camera)
        controller.capture()
    }

    private func driveSubject(_ subject: SessionController, phase: CaptureCyclePhase, elapsed: Double) {
        guard subject.pending == nil else { return }
        if phase == .ready || phase == .guiding, subject.state.keptShots.count >= 3, elapsed > 2 {
            subject.requestEnd()
            return
        }
        guard let shot = subject.state.currentShot else { return }
        switch phase {
        case .awaitingDecision where elapsed > 2.5 && subject.reviewImage(for: shot) != nil:
            subject.review(shot.number == 1 ? .deleted : .kept)
        case .editingNextFrame where elapsed > 3:
            if shot.number == 2, let draft = subject.draft, let reference = shot.referenceObservation {
                let k = draft.size.width / DemoScenario.imageSize.width
                var frame = DemoScenario.requestedFrame
                frame.center = frame.center * k
                subject.draft?.reference = reference
                subject.updateDraftFrame(frame)
                if elapsed > 5 { subject.sendInstruction() }
            } else {
                subject.resumeWithoutInstructions()
            }
        default:
            break
        }
    }
}

/// Debug-only harness for testing the live transport between two simulators (no camera available).
/// Flags: -ProfileName <name>, -AutoStart subject|photographer, -WriteInvitation, -JoinURL <url>,
/// -SyntheticCamera, -LiveAutopilot, -AutoExport.
@MainActor
final class LiveSmokeHarness {
    unowned let app: AppModel
    let driver = ScriptedDriver()
    private var task: Task<Void, Never>?
    private var exported = false
    var camera: DemoPhotographerCamera?

    init(app: AppModel) { self.app = app }

    static var args: [String] { ProcessInfo.processInfo.arguments }
    static func value(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    static var isActive: Bool { args.contains("-LiveAutopilot") || value("-JoinURL") != nil || value("-AutoStart") != nil }
    static var syntheticCamera: Bool { args.contains("-SyntheticCamera") }

    func apply() {
        if let name = Self.value("-ProfileName") { app.profile.name = name }
        if let role = Self.value("-AutoStart") {
            app.profile.defaultRole = role == "photographer" ? .photographer : .subject
            app.showStart = true
        }
        if Self.value("-JoinURL") != nil { app.showJoin = true }
        guard Self.args.contains("-LiveAutopilot") else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                self?.tick()
            }
        }
    }

    private func tick() {
        guard let session = app.session else { return }
        if session.state.lifecycle == .ended {
            if Self.args.contains("-AutoExport"), !exported, session.localRole == .subject, session.missingKeptOriginals == 0 {
                exported = true
                Task { await session.startExport(session.state.keptShots) }
            }
            if session.incomingExport != nil { Task { await session.respondToIncomingExport(accept: true) } }
            return
        }
        driver.tick(session, camera: camera)
    }

    static func writeInvitation(_ url: String) {
        guard args.contains("-WriteInvitation"),
              let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        try? url.write(to: docs.appending(path: "debug-invitation.txt"), atomically: true, encoding: .utf8)
    }
}
#endif
