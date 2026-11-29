import Observation
import SwiftUI

enum AppMode: Equatable { case live, demo }

enum AppTab: Hashable { case home, history, settings }

struct IncomingInvite: Identifiable {
    let id = UUID()
    var connection: PeerConnection
    var hello: Hello
    var peer: PeerID
    var resumeServiceName: String
    var localRole: SessionRole
    var expiresAt: Date
}

/// Composition root and app-level navigation (§9.1). The only place that constructs concrete services.
@MainActor
@Observable
final class AppModel {
    let mode: AppMode
    let profile: ProfileStore
    let localPeer: PeerID
    @ObservationIgnored let vault: MediaVault
    @ObservationIgnored let repository: HistoryRepository?
    let availability = AvailabilityService()

    var selectedTab: AppTab = .home
    var session: SessionController?
    var historyPath = NavigationPath()
    var sessions: [SessionSummary] = []
    var peers: [PeerSummary] = []
    var showStart = false { didSet { if showStart != oldValue { updateAvailability() } } }
    var showJoin = false { didSet { if showJoin != oldValue { updateAvailability() } } }
    var incomingInvite: IncomingInvite?
    var pairingPeer: PeerID?
    var banner: Toast?
    var homeVisible = true

    #if DIRECTOR_DEMO
    var demo: DemoDirector?
    @ObservationIgnored var smoke: LiveSmokeHarness?
    #endif

    init(mode: AppMode) {
        self.mode = mode
        self.profile = mode == .live ? ProfileStore() : ProfileStore(defaults: UserDefaults(suiteName: "director.demo") ?? .standard)
        localPeer = mode == .live ? LocalIdentity.peerID : PeerID(UUID(uuidString: "00000000-0000-4000-8000-00000000a001")!)
        vault = MediaVault(subdirectory: mode == .live ? "Media" : "DemoMedia")
        repository = (try? HistoryRepository.makeContainer(inMemory: mode == .demo)).map { HistoryRepository(modelContainer: $0) }
        availability.onInvite = { [weak self] connection, hello, peer, resumeName in
            self?.receivedInvite(connection: connection, hello: hello, peer: peer, resumeName: resumeName)
        }
    }

    func bootstrap() async {
        DirectorFonts.register()
        await vault.cleanupTemporaryFiles()
        if mode == .demo { await vault.removeAllSessions() }
        if mode == .live, let repository {
            try? await repository.markAbandonedAsPendingEnd()
            // Startup fallback for §10.4: unkept pixels of finished sessions are never kept around.
            for state in await repository.finishedStates() {
                var keep = Set<AssetID>()
                for shot in state.keptShots { keep.insert(shot.original.assetID); keep.insert(shot.review.assetID) }
                await vault.purge(session: state.sessionID, keeping: keep)
            }
        }
        #if DIRECTOR_DEMO
        if mode == .demo {
            let director = DemoDirector(app: self)
            demo = director
            await director.seed()
            await refresh()
            await director.applyLaunchArguments()
            return
        }
        if LiveSmokeHarness.isActive {
            let harness = LiveSmokeHarness(app: self)
            smoke = harness
            harness.apply()
        }
        #endif
        await refresh()
    }

    func refresh() async {
        guard let repository else { return }
        sessions = await repository.sessions()
        peers = await repository.peers()
        updateAvailability()
    }

    func updateAvailability() {
        guard mode == .live, session == nil, homeVisible, !showStart, !showJoin else {
            availability.stop()
            return
        }
        availability.start(peers: peers, localPeer: localPeer)
    }

    var hasActiveSession: Bool { session.map { $0.isActive } ?? false }

    func makeHello(sessionID: SessionID?, purpose: HelloPurpose) -> Hello {
        Hello(protocolMajor: WireProtocol.major, protocolMinor: WireProtocol.minor, peerID: localPeer,
              name: profile.displayName, sessionID: sessionID, purpose: purpose, capabilities: Capabilities())
    }

    // MARK: Session establishment

    /// Host side after an authenticated hello (QR or accepted remembered invite).
    func hostSession(connection: PeerConnection, hello: Hello, sessionID: SessionID, localRole: SessionRole, resumeServiceName: String) {
        let me = Participant(peerID: localPeer, name: profile.displayName, role: localRole)
        guard hello.peerID != localPeer else { connection.cancel(); return }
        let them = Participant(peerID: hello.peerID, name: SessionCopy.validatedName(hello.name) ?? "Partner", role: localRole.complement)
        let state = SessionState(sessionID: sessionID, photographer: localRole == .photographer ? me : them,
                                 subject: localRole == .subject ? me : them, startedAt: Date())
        // A QR join only proves possession of the code, not the claimed identity, so it always gets a
        // fresh secret; an existing remembered partner's secret is never handed to whoever scanned.
        let pairSecret: Data
        if case .pairInvite = hello.purpose, let existing = LocalIdentity.pairSecret(for: hello.peerID) {
            pairSecret = existing
        } else {
            pairSecret = Secrets.random()
        }
        LocalIdentity.setPairSecret(pairSecret, for: hello.peerID)
        let resumeKey = Secrets.random()
        connection.send(.welcome(Welcome(state: state, hostPeerID: localPeer, pairSecret: Base64URL.encode(pairSecret),
                                         resumeKey: Base64URL.encode(resumeKey))))
        let link = LiveSessionLink(connection: connection, isHost: true, serviceName: resumeServiceName, resumeKey: resumeKey,
                                   sessionID: sessionID, localPeer: localPeer, remotePeer: hello.peerID, localName: profile.displayName)
        begin(state: state, link: link)
    }

    /// Joiner side after a welcome. `expectedHost` is the identity from the scanned code or the invited partner.
    func joinSession(connection: PeerConnection, welcome: Welcome, expectedHost: PeerID, resumeServiceName: String) -> Bool {
        let s = welcome.state
        guard session == nil, s.role(of: localPeer) != nil,
              welcome.hostPeerID == expectedHost, s.partner(of: localPeer).peerID == expectedHost,
              s.photographer.peerID != s.subject.peerID, s.photographer.role == .photographer, s.subject.role == .subject,
              SessionCopy.validatedName(s.photographer.name) == s.photographer.name,
              SessionCopy.validatedName(s.subject.name) == s.subject.name,
              s.shots.isEmpty, s.sequence == 0, s.lifecycle == .active,
              let resumeKey = Base64URL.decode(welcome.resumeKey), resumeKey.count == 32,
              let pairSecret = Base64URL.decode(welcome.pairSecret), pairSecret.count == 32 else {
            connection.cancel()
            return false
        }
        LocalIdentity.setPairSecret(pairSecret, for: welcome.hostPeerID)
        let link = LiveSessionLink(connection: connection, isHost: false, serviceName: resumeServiceName, resumeKey: resumeKey,
                                   sessionID: welcome.state.sessionID, localPeer: localPeer, remotePeer: welcome.hostPeerID,
                                   localName: profile.displayName)
        begin(state: welcome.state, link: link)
        return true
    }

    func begin(state: SessionState, link: SessionLink, camera: PhotographerCamera? = nil, isDemo: Bool = false,
               personDetector: (@Sendable (Data) async -> [PersonPose])? = nil) {
        availability.stop()
        showStart = false
        showJoin = false
        let role = state.role(of: localPeer) ?? .subject
        var camera = camera ?? (role == .photographer ? LivePhotographerCamera() : nil)
        #if DIRECTOR_DEMO
        var detector = personDetector
        if LiveSmokeHarness.syntheticCamera, role == .photographer, !isDemo, let harness = smoke {
            let synthetic = DemoPhotographerCamera()
            harness.camera = synthetic
            camera = synthetic
            detector = { _ in await MainActor.run { harness.driver.lastCapturedPersons } }
        }
        let personDetector = detector
        #endif
        let controller = SessionController(state: state, localPeer: localPeer, link: link, camera: camera, vault: vault,
                                           repository: repository, profile: profile,
                                           personDetector: personDetector ?? Self.livePersonDetector, isDemo: isDemo)
        controller.onEnded = { [weak self] _ in Task { await self?.refresh() } }
        #if DIRECTOR_DEMO
        if let harness = smoke { controller.onCaptureStarted = { [weak harness] in harness?.driver.noteCapture(harness?.camera) } }
        #endif
        session = controller
        Task { await controller.start() }
    }

    @concurrent
    nonisolated static func livePersonDetector(_ data: Data) async -> [PersonPose] {
        PoseDetector.detect(imageData: data)
    }

    /// Done from the ended gallery or leaving an unreachable session.
    func leaveSession() {
        session?.close()
        session = nil
        selectedTab = .home
        #if DIRECTOR_DEMO
        demo?.sessionLeft()
        #endif
        Task { await refresh() }
    }

    // MARK: Remembered partners

    func pair(with peer: PeerSummary) {
        guard !hasActiveSession, pairingPeer == nil else { return }
        pairingPeer = peer.id
        let role = profile.defaultRole
        Task {
            defer { pairingPeer = nil }
            do {
                let hello = makeHello(sessionID: nil, purpose: .pairInvite(proposedRole: role))
                let (connection, reply, resumeName) = try await availability.invite(peer.id, proposedRole: role, hello: hello)
                // Another session started while we waited: leave this one cleanly.
                guard session == nil else {
                    connection.send(.leave)
                    connection.cancel()
                    return
                }
                switch reply {
                case .welcome(let welcome):
                    if !joinSession(connection: connection, welcome: welcome, expectedHost: peer.id, resumeServiceName: resumeName) {
                        banner = Toast(icon: .alert, message: "Couldn't start a session with \(peer.name).")
                    }
                case .reject(let reason):
                    connection.cancel()
                    banner = Toast(icon: .info, message: reason == .declined ? "\(peer.name) couldn't join right now." : "\(peer.name) is busy.")
                default:
                    connection.cancel()
                }
            } catch {
                banner = Toast(icon: .wifiOff, message: "Can't reach \(peer.name). Show your code instead.")
            }
        }
    }

    private func receivedInvite(connection: PeerConnection, hello: Hello, peer: PeerID, resumeName: String) {
        // Busy while showing or scanning a code, already pairing, or onboarding.
        guard session == nil, incomingInvite == nil, !showStart, !showJoin, pairingPeer == nil, !profile.needsOnboarding,
              case .pairInvite(let proposed) = hello.purpose else {
            connection.send(.reject(.busy))
            connection.cancel()
            return
        }
        connection.send(.inviteWaiting)
        let invite = IncomingInvite(connection: connection, hello: hello, peer: peer, resumeServiceName: resumeName,
                                    localRole: proposed.complement, expiresAt: Date().addingTimeInterval(30))
        incomingInvite = invite
        // Notice if the inviter gives up while the sheet is open.
        let inviteID = invite.id
        connection.replaceHandler { [weak self] event in
            guard case .closed = event else { return }
            Task { @MainActor in
                guard let self, self.incomingInvite?.id == inviteID else { return }
                self.incomingInvite = nil
                self.banner = Toast(icon: .info, message: "\(self.peers.first { $0.id == peer }?.name ?? "Your partner") cancelled the invitation.")
            }
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, self.incomingInvite?.id == invite.id else { return }
            self.answerInvite(accept: false)
        }
    }

    func answerInvite(accept: Bool) {
        guard let invite = incomingInvite else { return }
        incomingInvite = nil
        if accept && (invite.connection.isClosed || session != nil) {
            if session != nil { invite.connection.send(.reject(.busy)) }
            invite.connection.cancel()
            if session == nil { banner = Toast(icon: .info, message: "That invitation is no longer available.") }
            return
        }
        if accept {
            hostSession(connection: invite.connection, hello: invite.hello, sessionID: SessionID(), localRole: invite.localRole,
                        resumeServiceName: invite.resumeServiceName)
        } else {
            invite.connection.send(.reject(.declined))
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                invite.connection.cancel()
            }
        }
    }

    // MARK: History

    func openHistory(_ summary: SessionSummary) async -> SessionController? {
        if let live = session, live.id == summary.id { return live }
        guard let repository, let state = await repository.state(for: summary.id) else { return nil }
        let controller = SessionController(state: state, localPeer: localPeer, link: OfflineLink(), camera: nil, vault: vault,
                                           repository: repository, profile: profile, personDetector: Self.livePersonDetector,
                                           isDemo: mode == .demo)
        controller.linkQuality = .unreachable
        controller.localPendingEnd = summary.localPendingEnd
        var exports = await repository.exports(session: summary.id)
        // A save that was writing when the app stopped may or may not have completed (§15.2).
        for i in exports.indices {
            for (asset, value) in exports[i].states[localPeer] ?? [:] where value == .writing {
                exports[i].states[localPeer]?[asset] = .uncertain
            }
        }
        controller.exports = exports
        controller.markPartnerExportsUnavailable()
        await controller.loadLocalAvailability()
        return controller
    }

    func updateName(_ name: String) {
        profile.name = name
        session?.sendProfileName(name)
    }
}
