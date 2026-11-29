#if DIRECTOR_DEMO
import SwiftUI

/// Presentation/demo harness. Runs the real session controllers against a scripted partner and a
/// synthetic camera. Isolated from live data: in-memory history, separate media folder and profile.
@MainActor
final class DemoDirector {
    unowned let app: AppModel
    private var partner: SessionController?
    private var partnerCamera: DemoPhotographerCamera?
    private var localCamera: DemoPhotographerCamera?
    private var autopilot: Task<Void, Never>?
    private var partnerDriver = ScriptedDriver()
    private var localDriver = ScriptedDriver()
    private let partnerVault = MediaVault(subdirectory: "DemoPartner")
    private let realStart = Date()

    init(app: AppModel) { self.app = app }

    /// Wall clock frozen to the Oct 31, 2026 scenario, advancing in real time from 5:49 PM.
    var clock: () -> Date {
        let start = realStart
        return { DemoScenario.date(17, 49).addingTimeInterval(Date().timeIntervalSince(start)) }
    }

    func seed() async {
        await partnerVault.removeAllSessions()
        if app.profile.name == nil { app.profile.name = "Jess" }
        guard let repository = app.repository, await repository.sessions().isEmpty else { return }
        await seedEnded(partner: "Priya", peer: PeerID(UUID(uuidString: "00000000-0000-4000-8000-00000000b001")!),
                        date: DemoScenario.history[1].date, decisions: [.kept, .deleted, .kept, .kept, .deleted, .deleted, .kept, .deleted, .kept], hue: 0.55)
        await seedEnded(partner: "Marcus", peer: PeerID(UUID(uuidString: "00000000-0000-4000-8000-00000000b002")!),
                        date: DemoScenario.history[2].date, decisions: [.deleted, .kept, .deleted, .kept], hue: 0.3)
        await app.refresh()
    }

    private func seedEnded(partner name: String, peer: PeerID, date: Date, decisions: [ReviewDisposition], hue: Double) async {
        let partner = Participant(peerID: peer, name: name, role: .photographer)
        let me = Participant(peerID: app.localPeer, name: app.profile.displayName, role: .subject)
        let state = SessionState(sessionID: SessionID(), photographer: partner, subject: me, startedAt: date)
        var authority = SessionAuthority(state: state)
        for (i, decision) in decisions.enumerated() {
            let pose = DemoCameraPose(k: 0.9 + Double(i % 3) * 0.12, shift: Point2(x: Double(i % 2) * 40 - 20, y: 0), roll: 0)
            guard let shot = await makeShot(pose: pose, session: state.sessionID, at: date.addingTimeInterval(Double(i) * 40), vault: app.vault, hue: hue) else { continue }
            _ = authority.beginCapture()
            _ = authority.commitCapture(shot, now: shot.capturedAt)
            _ = authority.markReviewAvailable(authority.state.shots.last!.id, now: shot.capturedAt)
            let id = authority.state.shots.last!.id
            _ = authority.handle(.review(shotID: id, decision: decision, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: shot.capturedAt)
            _ = authority.handle(.resumeWithoutInstructions(shotID: id), operationID: OperationID(), actor: .subject, now: shot.capturedAt)
        }
        _ = authority.handle(.requestEnd, operationID: OperationID(), actor: .subject, now: date.addingTimeInterval(600))
        try? await app.repository?.save(state: authority.state, localPeer: app.localPeer, pendingEnd: false)
        try? await app.repository?.recordPeer(peer, name: name, at: date, kept: authority.state.keptShots.count)
    }

    private func makeShot(pose: DemoCameraPose, session: SessionID, at date: Date, vault: MediaVault, hue: Double) async -> ShotRecord? {
        guard let original = await Self.render(pose, width: 1500, hue: hue), let review = await Self.render(pose, width: 1080, hue: hue) else { return nil }
        guard let o = try? await vault.store(original, asset: AssetID(), kind: .original, uti: "public.jpeg", width: 1500, height: 2000, session: session),
              let r = try? await vault.store(review, asset: AssetID(), kind: .review, uti: "public.jpeg", width: 1080, height: 1440, session: session) else { return nil }
        let size = ImageSize(width: 1080, height: 1440)
        return ShotRecord(id: ShotID(), number: 0, capturedAt: date, decision: .unreviewed, decisionRevision: 0, guidanceOutcome: .undirected,
                          instructionID: nil, cameraConfigurationID: DemoScenario.cameraConfiguration, original: o, review: r,
                          referenceObservation: DemoArt.person(for: pose).observation(in: size), referenceRoll: pose.roll)
    }

    @concurrent
    private static func render(_ pose: DemoCameraPose, width: Int, hue: Double) async -> Data? {
        DemoArt.jpeg(pose: pose, width: width, quality: 0.82, hue: hue)
    }

    // MARK: Interactive session

    func startSession(localRole: SessionRole) {
        guard app.session == nil else { return }
        let (localLink, partnerLink) = DemoLink.pair()
        let partnerRole = localRole.complement
        let localName = localRole == .subject ? app.profile.displayName : "Tom"
        let partnerParticipant = partnerRole == .photographer ? DemoScenario.tom
            : Participant(peerID: PeerID(UUID(uuidString: "00000000-0000-4000-8000-00000000a003")!), name: "Jess", role: .subject)
        let me = Participant(peerID: app.localPeer, name: localName, role: localRole)
        let state = SessionState(sessionID: SessionID(), photographer: localRole == .photographer ? me : partnerParticipant,
                                 subject: localRole == .subject ? me : partnerParticipant, startedAt: DemoScenario.date(17, 47))

        let detector: @Sendable (Data) async -> [PersonPose] = { [weak self] _ in await self?.lastCapturedPersons() ?? [] }
        if localRole == .photographer { localCamera = DemoPhotographerCamera() } else { localCamera = nil }
        app.begin(state: state, link: localLink, camera: localCamera, isDemo: true, personDetector: detector)
        app.session?.now = clock
        app.session?.onCaptureStarted = { [weak self] in self?.noteLocalCapture() }

        let camera = partnerRole == .photographer ? DemoPhotographerCamera() : nil
        partnerCamera = camera
        let partnerProfile = ProfileStore(defaults: UserDefaults(suiteName: "director.demo.partner") ?? .standard)
        partnerProfile.teachingSeenVersion = ProfileStore.onboardingVersion
        let partner = SessionController(state: state, localPeer: partnerParticipant.peerID, link: partnerLink, camera: camera,
                                        vault: partnerVault, repository: nil, profile: partnerProfile, personDetector: detector, isDemo: true)
        partner.now = clock
        partner.showRoleToast = false
        partner.showTeaching = false
        self.partner = partner
        Task { await partner.start() }
        startAutopilot()
    }

    func sessionLeft() {
        autopilot?.cancel()
        partner?.close()
        partner = nil
        partnerCamera = nil
        localCamera = nil
    }

    private func startAutopilot() {
        autopilot?.cancel()
        partnerDriver = ScriptedDriver()
        localDriver = ScriptedDriver()
        autopilot = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                self?.tick()
            }
        }
    }

    /// Launch with -DemoAutoplay to let the scripted participant act on the local phone as well (presentation video).
    var autoplay: Bool { ProcessInfo.processInfo.arguments.contains("-DemoAutoplay") }

    private func tick() {
        guard let partner, let local = app.session else { return }
        partnerDriver.tick(partner, camera: partnerCamera)
        if autoplay {
            localDriver.tick(local, camera: localCamera)
        } else if local.localRole == .photographer {
            // The synthetic camera can't be moved by hand, so the simulated Photographer still follows cues.
            localDriver.follow(local, camera: localCamera)
        }
    }

    func lastCapturedPersons() -> [PersonPose] {
        let a = partnerDriver.lastCapturedPersons
        return a.isEmpty ? localDriver.lastCapturedPersons : a
    }

    /// Called when the local Photographer presses the shutter in a demo session.
    func noteLocalCapture() { localDriver.noteCapture(localCamera) }

    /// Launch-argument entry points for scripted screenshots and rehearsals.
    func applyLaunchArguments() async {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-DemoStart"), i + 1 < args.count {
            startSession(localRole: args[i + 1] == "photographer" ? .photographer : .subject)
        } else if args.contains("-DemoGallery") || args.contains("-DemoDetail") {
            await openFinalGallery()
            if args.contains("-DemoDetail") { app.session?.galleryInitialSelection = DemoScenario.shotID(4) }
        } else if let i = args.firstIndex(of: "-DemoSheet"), i + 1 < args.count {
            if args[i + 1] == "join" { app.showJoin = true } else { app.showStart = true }
        } else if let i = args.firstIndex(of: "-DemoTab"), i + 1 < args.count {
            app.selectedTab = args[i + 1] == "history" ? .history : (args[i + 1] == "settings" ? .settings : .home)
        }
    }

    // MARK: Fixture states

    /// Final seven-shot journal (3 kept of 7) as an ended gallery (D19–D21).
    func openFinalGallery() async {
        guard app.session == nil else { return }
        var authority = SessionAuthority(state: DemoScenario.initialState())
        let session = authority.state.sessionID
        for fixture in DemoScenario.shots {
            let kept = fixture.decision == .kept
            let pose = kept ? DemoCameraPose(k: 1.4 + Double(fixture.number) * 0.02, shift: Point2(x: 100, y: -60), roll: 0)
                : DemoCameraPose(k: 1, shift: .zero, roll: radians(-4))
            guard var shot = await makeShot(pose: pose, session: session, at: fixture.capturedAt, vault: app.vault, hue: 0.08) else { continue }
            shot.id = DemoScenario.shotID(fixture.number)
            _ = authority.beginCapture()
            _ = authority.commitCapture(shot, now: fixture.capturedAt)
            _ = authority.markReviewAvailable(shot.id, now: fixture.capturedAt)
            _ = authority.handle(.review(shotID: shot.id, decision: fixture.decision, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: fixture.capturedAt)
            _ = authority.handle(.resumeWithoutInstructions(shotID: shot.id), operationID: OperationID(), actor: .subject, now: fixture.capturedAt)
        }
        _ = authority.handle(.requestEnd, operationID: OperationID(), actor: .subject, now: DemoScenario.date(17, 54))
        let controller = SessionController(state: authority.state, localPeer: DemoScenario.jess.peerID, link: DemoNullLink(), camera: nil,
                                           vault: app.vault, repository: app.repository, profile: app.profile,
                                           personDetector: { _ in [] }, isDemo: true)
        controller.galleryPresented = true
        await controller.loadLocalAvailability()
        controller.persist()
        app.session = controller
    }
}

struct DemoStateCatalogView: View {
    let model: AppModel

    var body: some View {
        List {
            Section {
                Text("Presentation harness. Every state below runs the real reducers with a scripted partner and a labeled synthetic camera.")
                    .directorFont(.caption).foregroundStyle(DirectorColor.textSecondary)
            }
            Section("Entry") {
                row("D01 / D22 Home") { model.selectedTab = .home }
                row("D02 / D03 Start a session (code shown)") { model.selectedTab = .home; model.showStart = true }
                row("Join a session (scanner)") { model.selectedTab = .home; model.showJoin = true }
            }
            Section("Session loop (D04–D18)") {
                row("Jess's phone: Subject with Tom shooting") { model.selectedTab = .home; model.demo?.startSession(localRole: .subject) }
                row("Tom's phone: Photographer with Jess directing") { model.selectedTab = .home; model.demo?.startSession(localRole: .photographer) }
            }
            Section("After the session (D19–D21)") {
                row("Final gallery · 3 kept of 7") { Task { await model.demo?.openFinalGallery() } }
            }
            Section("Library (D23–D24)") {
                row("D23 History") { model.selectedTab = .history }
                row("D24 Settings") { model.selectedTab = .settings }
            }
        }
        .scrollContentBackground(.hidden)
        .background(DirectorColor.bgApp)
        .navigationTitle("Demo states")
    }

    private func row(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).directorFont(.body).foregroundStyle(DirectorColor.textPrimary)
                Spacer()
                DirectorIcon(.chevronRight, size: 16).foregroundStyle(DirectorColor.textSecondary)
            }
        }
        .disabled(model.session != nil)
    }
}
#endif
