import Foundation

enum SessionCommand: Codable, Sendable, Equatable {
    case review(shotID: ShotID, decision: ReviewDisposition, expectedRevision: UInt64)
    case undoDelete(shotID: ShotID, expectedRevision: UInt64)
    case sendInstruction(Instruction)
    case resumeWithoutInstructions(shotID: ShotID)
    case requestEnd
}

struct SessionClosure: Codable, Sendable, Equatable {
    var endedAt: Date
    var keptShotIDs: [ShotID]
    var capturedCount: Int
    var excludedUnreviewed: Int
    var captureInFlightExcluded: Bool
    var initiatedBy: SessionRole
}

enum SessionEvent: Codable, Sendable, Equatable {
    case shotCaptured(ShotRecord)
    case reviewAvailable(shotID: ShotID)
    case decisionCommitted(shotID: ShotID, decision: ReviewDisposition, revision: UInt64, undoWindow: Double?)
    case undoCommitted(shotID: ShotID, revision: UInt64)
    case instructionAccepted(Instruction)
    case resumedWithoutInstructions(shotID: ShotID)
    case sessionEnded(SessionClosure)
}

struct CommittedEvent: Codable, Sendable, Equatable {
    var sequence: UInt64
    var event: SessionEvent
    var operationID: OperationID?
}

enum CommandRejection: String, Codable, Sendable, Error, Equatable {
    case notAuthorized
    case wrongPhase
    case staleRevision
    case unknownShot
    case undoExpired
    case sessionEnded
    case invalidInstruction
}

enum CommandOutcome: Codable, Sendable, Equatable {
    case accepted(sequence: UInt64)
    case rejected(CommandRejection)
}

enum ApplyError: Error, Equatable {
    case duplicate
    case gap(expected: UInt64, got: UInt64)
}

/// Replicated session state. Both phones derive every count and decision from committed events (INV-04).
struct SessionState: Codable, Sendable, Equatable {
    var sessionID: SessionID
    var photographer: Participant
    var subject: Participant
    var startedAt: Date
    var lifecycle: SessionLifecycle = .active
    var phase: CaptureCyclePhase = .ready
    var sequence: UInt64 = 0
    var shots: [ShotRecord] = []
    var activeInstruction: Instruction?
    var latestInstructionRevision: UInt64 = 0
    /// Local deadline for Undo, derived from the authority's window at receipt time.
    var undoDeadline: Date?
    /// Seconds of Undo left when the authority sent this snapshot; receivers rebase it on their own clock.
    var undoRemaining: Double?
    var closure: SessionClosure?

    static let undoWindow: Double = 10

    func participant(for role: SessionRole) -> Participant { role == .photographer ? photographer : subject }
    func partner(of peer: PeerID) -> Participant { photographer.peerID == peer ? subject : photographer }
    func role(of peer: PeerID) -> SessionRole? {
        if photographer.peerID == peer { return .photographer }
        if subject.peerID == peer { return .subject }
        return nil
    }

    /// The shot inside the unresolved capture → review → frame cycle, if any.
    var currentShot: ShotRecord? {
        switch phase {
        case .deliveringReview, .awaitingDecision, .editingNextFrame: shots.last
        default: nil
        }
    }

    var keptShots: [ShotRecord] {
        if let closure { return closure.keptShotIDs.compactMap { id in shots.first { $0.id == id } } }
        return shots.filter { $0.decision == .kept }
    }

    var capturedCount: Int { closure?.capturedCount ?? shots.count }
    var unreviewedCount: Int { shots.filter { $0.decision == .unreviewed }.count }

    func shot(_ id: ShotID) -> ShotRecord? { shots.first { $0.id == id } }

    /// A replacement snapshot from the authority may only move this session forward (§10.5).
    func acceptsSnapshot(_ next: SessionState) -> Bool {
        guard next.sessionID == sessionID, next.photographer == photographer, next.subject == subject,
              next.startedAt == startedAt, next.sequence >= sequence else { return false }
        if lifecycle == .ended && next.lifecycle != .ended { return false }
        guard next.shots.count >= shots.count else { return false }
        for (mine, theirs) in zip(shots, next.shots) {
            guard mine.id == theirs.id, mine.number == theirs.number, mine.original == theirs.original,
                  mine.review == theirs.review else { return false }
        }
        if next.sequence == sequence { return next.shots == shots && next.lifecycle == lifecycle && next.phase == phase }
        return true
    }

    /// The recorded descriptor for an incoming asset, if this shot may still receive it.
    func expectedMedia(shotID: ShotID, media: MediaDescriptor) -> Bool {
        guard let shot = shot(shotID), media == shot.original || media == shot.review else { return false }
        if lifecycle == .ended { return closure?.keptShotIDs.contains(shotID) == true }
        return true
    }

    /// An export request is valid only for kept assets with matching hashes.
    func validExportItems(_ items: [ExportItem]) -> Bool {
        guard !items.isEmpty, Set(items).count == items.count else { return false }
        let kept = keptShots
        return items.allSatisfy { item in
            kept.contains { $0.id == item.shotID && $0.original.assetID == item.assetID && $0.original.sha256 == item.sha256 }
        }
    }

    func canUndo(_ shotID: ShotID, now: Date) -> Bool {
        guard lifecycle == .active, phase == .editingNextFrame, let shot = currentShot, shot.id == shotID,
              shot.decision == .deleted, let deadline = undoDeadline else { return false }
        return now <= deadline
    }

    mutating func apply(_ committed: CommittedEvent, receivedAt now: Date) throws(ApplyError) {
        if committed.sequence <= sequence { throw .duplicate }
        guard committed.sequence == sequence + 1 else { throw .gap(expected: sequence + 1, got: committed.sequence) }
        sequence = committed.sequence
        switch committed.event {
        case .shotCaptured(let shot):
            shots.append(shot)
            activeInstruction = nil
            undoDeadline = nil
            phase = .deliveringReview
        case .reviewAvailable:
            phase = .awaitingDecision
        case .decisionCommitted(let id, let decision, let revision, let window):
            if let i = shots.firstIndex(where: { $0.id == id }) {
                shots[i].decision = decision
                shots[i].decisionRevision = revision
            }
            let undoSeconds = window ?? Self.undoWindow
            undoDeadline = (decision == .deleted && undoSeconds > 0) ? now.addingTimeInterval(undoSeconds) : nil
            phase = .editingNextFrame
        case .undoCommitted(let id, let revision):
            if let i = shots.firstIndex(where: { $0.id == id }) {
                shots[i].decision = .unreviewed
                shots[i].decisionRevision = revision
            }
            undoDeadline = nil
            phase = .awaitingDecision
        case .instructionAccepted(let instruction):
            activeInstruction = instruction
            latestInstructionRevision = max(latestInstructionRevision, instruction.revision)
            undoDeadline = nil
            phase = .guiding
        case .resumedWithoutInstructions:
            activeInstruction = nil
            undoDeadline = nil
            phase = .ready
        case .sessionEnded(let closure):
            self.closure = closure
            lifecycle = .ended
            activeInstruction = nil
            undoDeadline = nil
            phase = .ready
        }
    }
}

/// Photographer-side committed-event authority (§10.1). Validates role and revision, deduplicates by
/// operation ID and emits strictly sequenced events. Pure; persistence and transport wrap it.
struct SessionAuthority: Sendable {
    private(set) var state: SessionState
    private(set) var ledger: [OperationID: CommandOutcome] = [:]
    /// Wall-clock deadline used for authority-side Undo validation.
    private(set) var undoDeadline: Date?
    private(set) var captureInFlight = false
    private(set) var log: [CommittedEvent] = []

    init(state: SessionState) { self.state = state }

    var captureAvailability: Result<Void, CommandRejection> {
        guard state.lifecycle == .active else { return .failure(.sessionEnded) }
        guard !captureInFlight else { return .failure(.wrongPhase) }
        switch state.phase {
        case .ready, .guiding: return .success(())
        default: return .failure(.wrongPhase)
        }
    }

    mutating func beginCapture() -> Bool {
        guard case .success = captureAvailability else { return false }
        captureInFlight = true
        return true
    }

    mutating func failCapture() { captureInFlight = false }

    /// Commit a durable still. Returns nil when the session ended while the capture was in flight.
    mutating func commitCapture(_ shot: ShotRecord, now: Date) -> CommittedEvent? {
        captureInFlight = false
        guard state.lifecycle == .active else { return nil }
        var shot = shot
        shot.number = state.shots.count + 1
        shot.decision = .unreviewed
        shot.decisionRevision = 0
        return append(.shotCaptured(shot), operationID: nil, now: now)
    }

    mutating func markReviewAvailable(_ shotID: ShotID, now: Date) -> CommittedEvent? {
        guard state.lifecycle == .active, state.phase == .deliveringReview, state.currentShot?.id == shotID else { return nil }
        return append(.reviewAvailable(shotID: shotID), operationID: nil, now: now)
    }

    mutating func handle(_ command: SessionCommand, operationID: OperationID, actor: SessionRole, now: Date) -> (CommandOutcome, [CommittedEvent]) {
        if let prior = ledger[operationID] { return (prior, []) }
        let result = validate(command, actor: actor, now: now)
        switch result {
        case .failure(let rejection):
            // Duplicate End after closure is idempotent success, not an error.
            if case .requestEnd = command, rejection == .sessionEnded {
                let outcome = CommandOutcome.accepted(sequence: state.sequence)
                ledger[operationID] = outcome
                return (outcome, [])
            }
            let outcome = CommandOutcome.rejected(rejection)
            ledger[operationID] = outcome
            return (outcome, [])
        case .success(let event):
            let committed = append(event, operationID: operationID, now: now)
            let outcome = CommandOutcome.accepted(sequence: committed.sequence)
            ledger[operationID] = outcome
            return (outcome, [committed])
        }
    }

    private func validate(_ command: SessionCommand, actor: SessionRole, now: Date) -> Result<SessionEvent, CommandRejection> {
        guard state.lifecycle == .active else { return .failure(.sessionEnded) }
        switch command {
        case .review(let shotID, let decision, let expected):
            guard actor == .subject else { return .failure(.notAuthorized) }
            guard state.phase == .awaitingDecision else { return .failure(.wrongPhase) }
            guard let shot = state.currentShot, shot.id == shotID else { return .failure(.unknownShot) }
            guard expected == shot.decisionRevision else { return .failure(.staleRevision) }
            guard decision != .unreviewed else { return .failure(.invalidInstruction) }
            return .success(.decisionCommitted(shotID: shotID, decision: decision, revision: shot.decisionRevision + 1,
                                               undoWindow: decision == .deleted ? SessionState.undoWindow : nil))
        case .undoDelete(let shotID, let expected):
            guard actor == .subject else { return .failure(.notAuthorized) }
            guard state.phase == .editingNextFrame else { return .failure(.undoExpired) }
            guard let shot = state.currentShot, shot.id == shotID else { return .failure(.unknownShot) }
            guard shot.decision == .deleted, expected == shot.decisionRevision else { return .failure(.staleRevision) }
            guard let deadline = undoDeadline, now <= deadline else { return .failure(.undoExpired) }
            return .success(.undoCommitted(shotID: shotID, revision: shot.decisionRevision + 1))
        case .sendInstruction(let instruction):
            guard actor == .subject else { return .failure(.notAuthorized) }
            guard state.phase == .editingNextFrame else { return .failure(.wrongPhase) }
            guard let shot = state.currentShot, shot.id == instruction.referenceShotID else { return .failure(.unknownShot) }
            guard shot.decision != .unreviewed else { return .failure(.wrongPhase) }
            guard instruction.revision > state.latestInstructionRevision else { return .failure(.staleRevision) }
            guard instruction.referenceHash == shot.original.sha256,
                  instruction.cameraConfigurationID == shot.cameraConfigurationID,
                  !instruction.dimensions.isEmpty,
                  instruction.dimensions == instruction.dimensions.sorted(),
                  FrameGeometry.isWithinBounds(instruction.frame, in: instruction.imageSize),
                  instruction.targetScale.isFinite, instruction.targetAnchor.isFinite, instruction.targetRoll.isFinite
            else { return .failure(.invalidInstruction) }
            return .success(.instructionAccepted(instruction))
        case .resumeWithoutInstructions(let shotID):
            guard actor == .subject else { return .failure(.notAuthorized) }
            guard state.phase == .editingNextFrame else { return .failure(.wrongPhase) }
            guard let shot = state.currentShot, shot.id == shotID else { return .failure(.unknownShot) }
            guard shot.decision != .unreviewed else { return .failure(.wrongPhase) }
            return .success(.resumedWithoutInstructions(shotID: shotID))
        case .requestEnd:
            let kept = state.shots.filter { $0.decision == .kept }.map(\.id)
            let closure = SessionClosure(
                endedAt: now,
                keptShotIDs: kept,
                capturedCount: state.shots.count,
                excludedUnreviewed: state.unreviewedCount,
                captureInFlightExcluded: captureInFlight,
                initiatedBy: actor
            )
            return .success(.sessionEnded(closure))
        }
    }

    private mutating func append(_ event: SessionEvent, operationID: OperationID?, now: Date) -> CommittedEvent {
        let committed = CommittedEvent(sequence: state.sequence + 1, event: event, operationID: operationID)
        try? state.apply(committed, receivedAt: now)
        switch event {
        case .decisionCommitted(_, let decision, _, let window):
            undoDeadline = decision == .deleted ? now.addingTimeInterval(window ?? SessionState.undoWindow) : nil
        case .shotCaptured, .undoCommitted, .instructionAccepted, .resumedWithoutInstructions, .sessionEnded:
            undoDeadline = nil
        case .reviewAvailable:
            break
        }
        log.append(committed)
        return committed
    }

    func events(after sequence: UInt64) -> [CommittedEvent] { log.filter { $0.sequence > sequence } }

    /// Seconds of Undo still allowed by the authority at `now`, or nil when Undo isn't available.
    func undoRemaining(now: Date) -> Double? {
        guard let undoDeadline, state.phase == .editingNextFrame, state.currentShot?.decision == .deleted else { return nil }
        let left = undoDeadline.timeIntervalSince(now)
        return left > 0 ? left : nil
    }

    /// Replay events with the Undo window rebased to what is left now, so a late replay can't offer
    /// an Undo the authority would reject.
    func replayEvents(after sequence: UInt64, now: Date) -> [CommittedEvent] {
        let remaining = undoRemaining(now: now) ?? 0
        return events(after: sequence).map { committed in
            guard case .decisionCommitted(let id, let decision, let revision, let window) = committed.event, window != nil else { return committed }
            var copy = committed
            copy.event = .decisionCommitted(shotID: id, decision: decision, revision: revision, undoWindow: remaining)
            return copy
        }
    }

    func snapshot(now: Date) -> SessionState {
        var s = state
        s.undoDeadline = nil
        s.undoRemaining = undoRemaining(now: now)
        return s
    }
}
