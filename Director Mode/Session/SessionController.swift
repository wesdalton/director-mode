import Observation
import SwiftUI
import UIKit

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var icon: DirectorIconName
    var message: String
    var action: ToastAction?
    /// nil = stays until replaced or acted on.
    var duration: Double? = 3
}

enum ToastAction: Equatable {
    case undoDelete(ShotID)
    case retryCommand
    case openSettings
    case retryExport(BatchID)

    var title: String {
        switch self {
        case .undoDelete: "Undo"
        case .retryCommand, .retryExport: "Retry"
        case .openSettings: "Settings"
        }
    }
}

enum MediaInboxItem: Sendable {
    case manifest(ShotID, MediaDescriptor)
    case chunk(AssetID, UInt64, Data)
}

struct PendingCommand: Equatable {
    var operationID: OperationID
    var command: SessionCommand
    var timedOut = false
}

/// Subject's local, unsent framing draft for the current shot (§7.6, §10.2 FrameDraft).
struct FrameDraft: Equatable {
    var shotID: ShotID
    var size: ImageSize
    var reference: SubjectObservation?
    var frame: FrameTransform
    var candidates: [PersonCandidate] = []
    var selectingCandidate = false
    var detectionFinished = false
    var message: String?

    var plan: FramePlan { FramePlan(size: size, referenceAnchor: reference?.anchor ?? size.center, frame: frame) }
    var isProvisional: Bool { reference == nil }
}

/// The per-session store used by session UI (§9.2). The Photographer instance owns the
/// committed-event authority; the Subject instance holds a replica fed by committed events.
@MainActor
@Observable
final class SessionController: Identifiable {
    let id: SessionID
    let localPeer: PeerID
    let localRole: SessionRole
    let isDemo: Bool
    private(set) var state: SessionState
    @ObservationIgnored var authority: SessionAuthority?
    @ObservationIgnored let link: SessionLink
    @ObservationIgnored let camera: PhotographerCamera?
    @ObservationIgnored let vault: MediaVault
    @ObservationIgnored let repository: HistoryRepository?
    @ObservationIgnored let profile: ProfileStore
    @ObservationIgnored let personDetector: @Sendable (Data) async -> [PersonPose]
    @ObservationIgnored let previewRenderer = PreviewRenderer()

    var linkQuality: LinkQuality = .connected
    var partnerPaused = false
    var partnerLeft = false
    var partnerNameOverride: String?
    var captureInFlight = false
    var captureFlash = false
    var cameraError: CameraError?
    var cameraInterrupted = false
    var capabilities: CameraCapabilities?
    var cameraConfigurationID = CameraConfigurationID()
    var flashOn = false
    var zoomTwoX = false
    var guidance: GuidanceSnapshot?
    var guidanceReceivedUptime: Double = 0
    var toast: Toast?
    var pending: PendingCommand?
    var draft: FrameDraft?
    var reviewImages: [ShotID: UIImage] = [:]
    var showTeaching: Bool
    var showRoleToast: Bool
    var endSheetPresented = false
    var galleryPresented = false
    /// The Photographer can't shoot while browsing, so guidance pauses (§7.4).
    var activeGalleryPresented = false {
        didSet {
            guard localRole == .photographer, activeGalleryPresented != oldValue else { return }
            if activeGalleryPresented { revokeGuidanceOnPhotographer() } else { guidanceState = GuidanceReducer.State() }
        }
    }
    var galleryInitialSelection: ShotID?
    var localPendingEnd = false
    var exports: [ExportBatch] = []
    var incomingExport: ExportRequest?
    var availableOriginals: Set<AssetID> = []
    /// Debug builds only: live pose readout for calibrating guidance on devices.
    var poseDebug: String?
    var isClosed = false

    @ObservationIgnored var guidanceReducer: GuidanceReducer?
    @ObservationIgnored var guidanceState = GuidanceReducer.State()
    @ObservationIgnored var lastGuidanceSent: Double = 0
    @ObservationIgnored var lastMeasurement: GuidanceMeasurement?
    @ObservationIgnored var trackedAnchor: Point2?
    @ObservationIgnored var sizeHistory: [Double] = []
    @ObservationIgnored var unacknowledged: [AssetID: (ShotID, MediaDescriptor)] = [:]
    @ObservationIgnored var mediaQueue: Task<Void, Never>?
    @ObservationIgnored var persistTask: Task<Void, Never>?
    @ObservationIgnored var exportSaveTask: Task<Void, Never>?
    /// Manifests and chunks are handled strictly in arrival order by one consumer.
    @ObservationIgnored var mediaInbox: AsyncStream<MediaInboxItem>.Continuation?
    @ObservationIgnored var mediaInboxTask: Task<Void, Never>?
    @ObservationIgnored var nackCounts: [AssetID: Int] = [:]
    @ObservationIgnored var lastReplayRequest: (sequence: UInt64, at: Double)?
    @ObservationIgnored var linkGeneration = 0
    @ObservationIgnored var savingBatches: Set<BatchID> = []
    @ObservationIgnored var pendingReceipts: [BatchID: [ExportReceipt]] = [:]
    @ObservationIgnored var zoomInFlight = false
    @ObservationIgnored var sentGeneration: [AssetID: Int] = [:]
    /// Photographer: where to resume each unfinished transfer, as reported by the Subject.
    @ObservationIgnored var resumeOffsets: [AssetID: UInt64] = [:]
    @ObservationIgnored var resendAfterReconnectPending = false
    @ObservationIgnored var pendingTimeout: Task<Void, Never>?
    @ObservationIgnored var toastTask: Task<Void, Never>?
    @ObservationIgnored var watchdog: Task<Void, Never>?
    @ObservationIgnored var foreground = true
    /// Wall clock for capture timestamps; demo builds inject the frozen Oct 31 scenario clock.
    @ObservationIgnored var now: () -> Date = { Date() }
    /// Demo catalog only: closes a static fixture state.
    @ObservationIgnored var demoFixtureClose: (() -> Void)?
    @ObservationIgnored var onCaptureStarted: (() -> Void)?
    @ObservationIgnored var onEnded: ((SessionController) -> Void)?

    init(state: SessionState, localPeer: PeerID, link: SessionLink, camera: PhotographerCamera?, vault: MediaVault,
         repository: HistoryRepository?, profile: ProfileStore, personDetector: @escaping @Sendable (Data) async -> [PersonPose],
         isDemo: Bool) {
        id = state.sessionID
        self.state = state
        self.localPeer = localPeer
        localRole = state.role(of: localPeer) ?? .subject
        self.link = link
        self.camera = camera
        self.vault = vault
        self.repository = repository
        self.profile = profile
        self.personDetector = personDetector
        self.isDemo = isDemo
        showTeaching = (state.role(of: localPeer) == .subject) && profile.shouldShowTeaching
        showRoleToast = state.role(of: localPeer) == .photographer
        if localRole == .photographer { authority = SessionAuthority(state: state) }
        link.onEvent = { [weak self] event in self?.handle(event) }
        let (stream, continuation) = AsyncStream<MediaInboxItem>.makeStream()
        mediaInbox = continuation
        mediaInboxTask = Task { [weak self] in
            for await item in stream {
                guard let self else { return }
                switch item {
                case .manifest(let shotID, let media): await self.beginIncoming(shotID: shotID, media: media)
                case .chunk(let asset, let offset, let data): await self.receiveChunk(asset, offset: offset, data: data)
                }
            }
        }
        if let live = link as? LiveSessionLink {
            live.lastSequenceProvider = { [weak self] in self?.state.sequence ?? 0 }
        }
    }

    var partner: Participant { state.partner(of: localPeer) }
    var partnerName: String { partnerNameOverride ?? partner.name }
    var localName: String { state.participant(for: localRole).name }
    var isActive: Bool { state.lifecycle == .active && !localPendingEnd }
    var linkAvailable: Bool { linkQuality == .connected || linkQuality == .slow }

    func start() async {
        persist()
        updateIdleTimer()
        if localRole == .photographer { await startCamera() }
        guard !isClosed else { return }
        startWatchdog()
        if showRoleToast {
            show(Toast(icon: .camera, message: "You're the Photographer · \(partnerName) will send you directions.", duration: 4))
            showRoleToast = false
        }
        Task { await loadLocalAvailability() }
    }

    // MARK: Event handling

    func handle(_ event: SessionLinkEvent) {
        switch event {
        case .control(let message): handleControl(message)
        case .preview(let header, let jpeg):
            // Only the Subject renders the partner's camera.
            guard localRole == .subject else { return }
            previewRenderer.enqueue(header: header, jpeg: jpeg)
        case .chunk(let asset, let offset, let data):
            guard localRole == .subject else { return }
            mediaInbox?.yield(.chunk(asset, offset, data))
        case .quality(let q):
            linkQuality = q
            if q != .connected && q != .slow { revokeGuidanceOnPhotographer() }
            updatePreviewStreaming()
        case .resumed:
            linkQuality = .connected
            partnerLeft = false
            // A reconnect only completes while both apps are foreground, so the partner is no longer paused.
            partnerPaused = false
            reconcileAfterResume()
        }
    }

    private func handleControl(_ message: ControlMessage) {
        switch message {
        case .event(let committed):
            guard localRole == .subject else { return }
            applyRemote(committed)
        case .snapshot(let snapshot):
            guard localRole == .subject, state.acceptsSnapshot(snapshot) else { return }
            let old = state
            var next = snapshot
            // Undo time is rebased on this phone's clock from what the authority had left.
            next.undoDeadline = snapshot.undoRemaining.map { Date().addingTimeInterval($0) }
            next.undoRemaining = nil
            state = next
            didChange(from: old)
        case .replayRequest(let after):
            guard localRole == .photographer, let authority else { return }
            let events = authority.replayEvents(after: after, now: Date())
            if events.isEmpty || events.first?.sequence != after + 1 {
                link.send(.snapshot(authority.snapshot(now: Date())))
            } else {
                events.forEach { link.send(.event($0)) }
            }
        case .command(let envelope):
            guard localRole == .photographer else { return }
            handleCommand(envelope)
        case .commandResult(let op, let outcome):
            guard pending?.operationID == op else { return }
            pendingTimeout?.cancel()
            let command = pending?.command
            pending = nil
            if toast?.action == .retryCommand { toast = nil }
            if case .rejected(let reason) = outcome { handleRejection(reason, command: command) }
        case .guidance(let snapshot):
            guard localRole == .subject, snapshot.instructionID == state.activeInstruction?.id else { return }
            let wasMatched = guidance?.allMatched ?? false
            let previousCompleted = guidance?.completed.count ?? 0
            guidance = snapshot
            guidanceReceivedUptime = ProcessInfo.processInfo.systemUptime
            announceGuidanceTransition(wasMatched: wasMatched, previousCompleted: previousCompleted, snapshot: snapshot)
        case .guidanceCleared:
            guidance = nil
        case .mediaManifest(let shotID, let media):
            guard localRole == .subject else { return }
            mediaInbox?.yield(.manifest(shotID, media))
        case .durableReceipt(let asset, let sha):
            handleReceipt(asset, sha: sha)
        case .mediaNack(let asset):
            handleNack(asset)
        case .transferProgress(let progress):
            guard localRole == .photographer else { return }
            for p in progress where unacknowledged[p.assetID] != nil { resumeOffsets[p.assetID] = p.received }
            if resendAfterReconnectPending {
                resendAfterReconnectPending = false
                resendUnacknowledged()
            }
        case .resumeHint:
            break
        case .exportRequest(let request):
            // Only the partner may ask, only for this phone, only for kept photos with matching hashes.
            guard request.sessionID == state.sessionID, request.initiator == partner.peerID,
                  request.destinations.contains(localPeer), state.validExportItems(request.items) else { return }
            if let existing = exports.first(where: { $0.request.batchID == request.batchID }) {
                // A retry from the partner re-asks only if this phone hasn't saved everything.
                let mine = existing.states[localPeer]?.values.map { $0 } ?? []
                guard mine.contains(where: { $0 == .declined || $0 == .failed || $0 == .uncertain || $0 == .unavailable }) else { return }
            }
            if incomingExport == nil { incomingExport = request }
        case .exportConsent:
            break
        case .exportReceipt(let receipt):
            // A receipt only reports the sender's own save.
            guard receipt.device == partner.peerID else { return }
            applyExportReceipt(receipt)
        case .profileUpdate(let name):
            if let valid = SessionCopy.validatedName(name) { partnerNameOverride = valid }
        case .paused:
            partnerPaused = true
            revokeGuidanceOnPhotographer()
            updatePreviewStreaming()
        case .resumed:
            partnerPaused = false
            updatePreviewStreaming()
        case .leave:
            partnerLeft = true
            if state.lifecycle == .active { linkQuality = .unreachable }
            markPartnerExportsUnavailable()
        case .ping, .pong, .hello, .welcome, .reject, .inviteWaiting:
            break
        }
    }

    private func applyRemote(_ committed: CommittedEvent) {
        let old = state
        do {
            try state.apply(committed, receivedAt: Date())
            didChange(from: old)
        } catch ApplyError.duplicate {
            return
        } catch {
            requestReplay()
        }
    }

    /// One replay request per gap; repeated gap events while it's in flight don't multiply replays.
    func requestReplay() {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastReplayRequest, last.sequence == state.sequence, now - last.at < 2 { return }
        lastReplayRequest = (state.sequence, now)
        link.send(.replayRequest(afterSequence: state.sequence))
    }

    /// Photographer: commit and broadcast authority events.
    func broadcast(_ events: [CommittedEvent]) {
        guard let authority, !events.isEmpty else { return }
        let old = state
        state = authority.state
        events.forEach { link.send(.event($0)) }
        didChange(from: old)
    }

    /// Side effects of committed state changes shared by both roles.
    func didChange(from old: SessionState) {
        persist()
        if old.phase != state.phase { updatePreviewStreaming() }
        if old.activeInstruction?.id != state.activeInstruction?.id { instructionChanged() }

        if localRole == .subject {
            if state.phase == .editingNextFrame, let shot = state.currentShot {
                if draft?.shotID != shot.id { makeDraft(for: shot) }
            } else if state.phase != .editingNextFrame {
                draft = nil
            }
            if let shot = state.currentShot, old.shot(shot.id)?.decision != shot.decision, state.phase == .editingNextFrame {
                switch shot.decision {
                case .deleted:
                    if let deadline = state.undoDeadline, deadline.timeIntervalSinceNow > 0.5 {
                        show(Toast(icon: .trash, message: "Deleted Shot \(shot.number)", action: .undoDelete(shot.id), duration: deadline.timeIntervalSinceNow))
                    } else {
                        show(Toast(icon: .trash, message: "Deleted Shot \(shot.number)"))
                    }
                case .kept:
                    show(Toast(icon: .circleCheck, message: "Kept Shot \(shot.number)"))
                case .unreviewed:
                    break
                }
            }
            if old.phase == .editingNextFrame, state.phase != .editingNextFrame, case .undoDelete? = toast?.action { toast = nil }
            if old.phase == .editingNextFrame && state.phase == .awaitingDecision, let shot = state.currentShot {
                show(Toast(icon: .undo, message: "Shot \(shot.number) is back for review"))
            }
        }
        if old.phase != .awaitingDecision && state.phase == .awaitingDecision {
            // A new durable review replaces active-gallery browsing on the Subject (§7.4).
            if localRole == .subject { activeGalleryPresented = false }
            AccessibilityNotification.Announcement(localRole == .subject ? "New shot to review" : "Waiting for \(partnerName)").post()
        }
        if localRole == .photographer, old.shots.map(\.decision) != state.shots.map(\.decision) { resendKeptOriginalsIfNeeded() }
        if old.lifecycle == .active && state.lifecycle == .ended { finalizeEnd() }
    }

    // MARK: Subject commands

    func submit(_ command: SessionCommand) {
        guard pending == nil, linkAvailable || isDemo else {
            if !linkAvailable { show(Toast(icon: .wifiOff, message: "Can't reach \(partnerName). Try again when reconnected.")) }
            return
        }
        let op = OperationID()
        pending = PendingCommand(operationID: op, command: command)
        sendPending()
    }

    private func sendPending() {
        guard let pending else { return }
        link.send(.command(CommandEnvelope(operationID: pending.operationID, expectedSequence: state.sequence, command: pending.command)))
        pendingTimeout?.cancel()
        pendingTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self, self.pending?.operationID == pending.operationID else { return }
            self.pending?.timedOut = true
            self.show(Toast(icon: .wifiOff, message: "Updating… taking longer than usual", action: .retryCommand, duration: nil))
        }
    }

    /// Retries with the same operation ID so the authority can deduplicate (§8 intent timeout).
    func retryPending() {
        if toast?.action == .retryCommand { toast = nil }
        guard pending != nil else { return }
        pending?.timedOut = false
        sendPending()
    }

    func clearPendingCommand() {
        pendingTimeout?.cancel()
        pending = nil
        if toast?.action == .retryCommand { toast = nil }
    }

    func cancelPending() {
        pendingTimeout?.cancel()
        pending = nil
        if toast?.action == .retryCommand { toast = nil }
    }

    private func handleRejection(_ reason: CommandRejection, command: SessionCommand?) {
        switch reason {
        case .undoExpired:
            show(Toast(icon: .info, message: "That decision can no longer be undone."))
        case .sessionEnded:
            show(Toast(icon: .info, message: "The session already ended."))
        case .staleRevision, .wrongPhase, .unknownShot:
            requestReplay()
            show(Toast(icon: .refresh, message: "Updated to \(partnerName)'s latest shot."))
        case .invalidInstruction:
            show(Toast(icon: .alert, message: "Those directions couldn't be sent. Adjust the frame and try again."))
        case .notAuthorized:
            show(Toast(icon: .alert, message: "Only \(localRole == .subject ? "the Photographer" : "the Subject") can do that."))
        }
    }

    func review(_ decision: ReviewDisposition) {
        guard localRole == .subject, state.phase == .awaitingDecision, let shot = state.currentShot else { return }
        submit(.review(shotID: shot.id, decision: decision, expectedRevision: shot.decisionRevision))
    }

    func undoDelete() {
        guard let shot = state.currentShot, state.canUndo(shot.id, now: Date()) else {
            show(Toast(icon: .info, message: "That decision can no longer be undone."))
            return
        }
        toast = nil
        submit(.undoDelete(shotID: shot.id, expectedRevision: shot.decisionRevision))
    }

    func resumeWithoutInstructions() {
        guard let shot = state.currentShot, state.phase == .editingNextFrame else { return }
        submit(.resumeWithoutInstructions(shotID: shot.id))
    }

    func requestEnd() {
        endSheetPresented = false
        if localRole == .photographer {
            guard var authority else { return }
            let (_, events) = authority.handle(.requestEnd, operationID: OperationID(), actor: .photographer, now: Date())
            self.authority = authority
            broadcast(events)
        } else {
            submit(.requestEnd)
        }
    }

    /// Records a local end intent while the partner is unreachable (§7.7). Not a remote acknowledgment.
    func endOnThisPhone() {
        endSheetPresented = false
        activeGalleryPresented = false
        clearPendingCommand()
        localPendingEnd = true
        camera?.stop()
        updateIdleTimer()
        persist()
        // Unkept pixels are removed now; only photos already kept stay (§10.4).
        purgeUnkept()
        galleryPresented = true
        link.close()
        onEnded?(self)
    }

    // MARK: Toasts

    func show(_ toast: Toast) {
        self.toast = toast
        toastTask?.cancel()
        guard let duration = toast.duration else { return }
        let id = toast.id
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self, self.toast?.id == id else { return }
            self.toast = nil
        }
    }

    func performToastAction(_ action: ToastAction) {
        switch action {
        case .undoDelete: undoDelete()
        case .retryCommand: retryPending()
        case .openSettings: SystemSettings.open()
        case .retryExport(let id): Task { await retryExport(id) }
        }
    }

    // MARK: Lifecycle

    /// Saves are chained so they reach the store in the order they were made.
    func persist() {
        guard let repository else { return }
        let snapshot = state, peer = localPeer, pendingEnd = localPendingEnd, previous = persistTask
        persistTask = Task {
            await previous?.value
            try? await repository.save(state: snapshot, localPeer: peer, pendingEnd: pendingEnd)
        }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            guard foreground else { return }
            foreground = false
            updateIdleTimer()
            link.pause()
            if localRole == .photographer {
                revokeGuidanceOnPhotographer()
                camera?.stop()
            }
        case .active:
            guard !foreground else { return }
            foreground = true
            updateIdleTimer()
            link.resume()
            if localRole == .photographer, isActive {
                guidanceState = GuidanceReducer.State()
                Task { await startCamera() }
            }
        default:
            break
        }
    }

    private func finalizeEnd() {
        camera?.stop()
        updateIdleTimer()
        guidance = nil
        guidanceReducer = nil
        draft = nil
        endSheetPresented = false
        activeGalleryPresented = false
        let lostChange = pending.map { Self.isUserChange($0.command) } ?? false
        clearPendingCommand()
        let kept = state.keptShots
        var keep = Set<AssetID>()
        for shot in kept { keep.insert(shot.original.assetID); keep.insert(shot.review.assetID) }
        let session = state.sessionID
        let vault = self.vault
        // Kept originals still owed to the Subject are re-sent before cleanup of unkept pixels.
        if localRole == .photographer {
            for shot in kept where unacknowledged[shot.original.assetID] != nil { enqueueSend(shot.id, shot.original) }
            for (asset, _) in unacknowledged where !keep.contains(asset) { unacknowledged.removeValue(forKey: asset) }
        }
        Task { await vault.purge(session: session, keeping: keep) }
        if let repository {
            let partner = self.partner, kept = kept.count, end = state.closure?.endedAt ?? Date()
            Task { try? await repository.recordPeer(partner.peerID, name: partner.name, at: end, kept: kept) }
        }
        galleryPresented = true
        if lostChange {
            show(Toast(icon: .info, message: "Your last change didn't reach \(partnerName) before the session ended.", duration: 6))
        }
        UIAccessibility.post(notification: .announcement, argument: "Session ended")
        onEnded?(self)
    }

    static func isUserChange(_ command: SessionCommand) -> Bool {
        switch command {
        case .review, .undoDelete, .sendInstruction, .resumeWithoutInstructions: true
        case .requestEnd: false
        }
    }

    /// Leave the ended session; foreground-only peer work stops, receipts already recorded remain.
    func purgeUnkept() {
        var keep = Set<AssetID>()
        for shot in state.keptShots { keep.insert(shot.original.assetID); keep.insert(shot.review.assetID) }
        let vault = self.vault, session = state.sessionID
        Task { await vault.purge(session: session, keeping: keep) }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        markPartnerExportsUnavailable()
        watchdog?.cancel()
        mediaInbox?.finish()
        camera?.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        link.close()
        persist()
    }

    private func startWatchdog() {
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                self.tickWatchdog()
            }
        }
    }

    private func tickWatchdog() {
        let now = ProcessInfo.processInfo.systemUptime
        if localRole == .photographer, foreground, !partnerPaused, !activeGalleryPresented, let reducer = guidanceReducer, var m = lastMeasurement, now - m.frameTime > 0.3 {
            // No fresh pose sample: re-evaluate so staleness revokes readiness.
            m.subjectIssue = .staleMeasurement
            let (s, snapshot) = reducer.reduce(guidanceState, measurement: m, now: now)
            guidanceState = s
            if guidance != snapshot { publishGuidance(snapshot, force: true) }
        }
        let livePhase = state.phase == .ready || state.phase == .guiding || state.phase == .capturing
        if localRole == .subject, livePhase, state.lifecycle == .active, linkQuality == .connected || linkQuality == .slow {
            let age = previewRenderer.age
            let newQuality: LinkQuality = (age > 1.5 && age.isFinite && !partnerPaused && state.phase != .editingNextFrame) ? .slow : .connected
            if newQuality != linkQuality { linkQuality = newQuality }
        }
    }

    /// Both phones keep the screen awake during an active foreground session (§12.4): the Subject watches
    /// live view without touching the screen and would otherwise auto-lock and pause the session.
    func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isActive && foreground && !isClosed
    }

    /// Live preview is only sent while the Subject is actually watching it and the link can carry it;
    /// during review delivery the review image gets the bandwidth.
    func updatePreviewStreaming() {
        guard localRole == .photographer, let camera else { return }
        let watching = state.phase == .ready || state.phase == .guiding || state.phase == .capturing
        camera.setPreviewStreaming(isActive && foreground && linkAvailable && !partnerPaused && watching)
    }

    private func reconcileAfterResume() {
        if foreground { link.send(.resumed) }
        resendPendingExportRequests()
        if localRole == .subject {
            // Tell the Photographer how far each unfinished photo got, so it continues instead of restarting.
            let vault = self.vault, link = self.link
            Task {
                let progress = await vault.incomingProgress()
                link.send(.transferProgress(progress))
            }
            lastReplayRequest = nil
            requestReplay()
            if pending != nil { retryPending() }
        } else if let authority {
            link.send(.snapshot(authority.snapshot(now: Date())))
            linkGeneration += 1
            nackCounts = [:]
            resumeOffsets = [:]
            // Wait briefly for the Subject's transfer progress; resend from scratch if it doesn't come.
            resendAfterReconnectPending = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, self.resendAfterReconnectPending else { return }
                self.resendAfterReconnectPending = false
                self.resendUnacknowledged()
            }
            camera?.newMediaEpoch()
            guidanceState = GuidanceReducer.State()
        }
    }
}
