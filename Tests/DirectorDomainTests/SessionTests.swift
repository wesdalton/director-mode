import Foundation
import Testing
@testable import DirectorDomain

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func makeAuthority() -> SessionAuthority { SessionAuthority(state: DemoScenario.initialState()) }

private func capture(_ a: inout SessionAuthority, number: Int, outcome: GuidanceOutcome = .undirected) -> ShotID {
    let began1 = a.beginCapture()
    #expect(began1)
    let record = DemoScenario.shotRecord(DemoScenario.shots[number - 1], outcome: outcome)
    _ = a.commitCapture(record, now: now)
    _ = a.markReviewAvailable(record.id, now: now)
    return record.id
}

@Suite("Session authority §9–10")
struct SessionTests {
    @Test("Capture → review → keep → frame → instruction → guiding")
    func happyPath() {
        var a = makeAuthority()
        let shot = capture(&a, number: 1)
        #expect(a.state.phase == .awaitingDecision)
        let (o1, e1) = a.handle(.review(shotID: shot, decision: .kept, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: now)
        #expect(o1 == .accepted(sequence: 3) && e1.count == 1)
        #expect(a.state.phase == .editingNextFrame)
        let plan = FramePlan(size: .reference, referenceAnchor: DemoScenario.referenceObservation.anchor, frame: DemoScenario.requestedFrame)
        let ins = plan.makeInstruction(id: InstructionID(), revision: 1, shot: a.state.currentShot!, observation: DemoScenario.referenceObservation, referenceRoll: 0)
        let (o2, _) = a.handle(.sendInstruction(ins), operationID: OperationID(), actor: .subject, now: now)
        #expect(o2 == .accepted(sequence: 4))
        #expect(a.state.phase == .guiding && a.state.activeInstruction == ins)
        // Early shutter during guidance is allowed (ACC-13).
        let began2 = a.beginCapture()
        #expect(began2)
    }

    @Test("Rapid double shutter yields exactly one unresolved shot (ACC-12)")
    func doubleShutter() {
        var a = makeAuthority()
        let began3 = a.beginCapture()
        #expect(began3)
        let began4 = a.beginCapture()
        #expect(!began4)
        _ = a.commitCapture(DemoScenario.shotRecord(DemoScenario.shots[0]), now: now)
        let began5 = a.beginCapture()
        #expect(!began5)
        #expect(a.state.shots.count == 1)
    }

    @Test("Only the Subject decides; only expected revisions apply (INV-01, ACC-14)")
    func authorization() {
        var a = makeAuthority()
        let shot = capture(&a, number: 1)
        #expect(a.handle(.review(shotID: shot, decision: .kept, expectedRevision: 0), operationID: OperationID(), actor: .photographer, now: now).0 == .rejected(.notAuthorized))
        #expect(a.handle(.review(shotID: shot, decision: .kept, expectedRevision: 7), operationID: OperationID(), actor: .subject, now: now).0 == .rejected(.staleRevision))
        #expect(a.handle(.review(shotID: ShotID(), decision: .kept, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: now).0 == .rejected(.unknownShot))
    }

    @Test("Same operation ID returns the original result without new events (ACC-30)")
    func idempotency() {
        var a = makeAuthority()
        let shot = capture(&a, number: 1)
        let op = OperationID()
        let first = a.handle(.review(shotID: shot, decision: .deleted, expectedRevision: 0), operationID: op, actor: .subject, now: now)
        let again = a.handle(.review(shotID: shot, decision: .deleted, expectedRevision: 0), operationID: op, actor: .subject, now: now)
        #expect(first.0 == again.0)
        #expect(again.1.isEmpty)
        #expect(a.state.sequence == 3)
    }

    @Test("Undo within the window returns to unreviewed, not kept (ACC-15)")
    func undoWithinWindow() {
        var a = makeAuthority()
        let shot = capture(&a, number: 1)
        _ = a.handle(.review(shotID: shot, decision: .deleted, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: now)
        let (o, _) = a.handle(.undoDelete(shotID: shot, expectedRevision: 1), operationID: OperationID(), actor: .subject, now: now.addingTimeInterval(5))
        #expect(o == .accepted(sequence: 4))
        #expect(a.state.shot(shot)?.decision == .unreviewed)
        #expect(a.state.phase == .awaitingDecision)
        #expect(a.state.keptShots.isEmpty)
    }

    @Test("Undo after expiry or after instructions is rejected (ACC-16)")
    func undoExpired() {
        var a = makeAuthority()
        let shot = capture(&a, number: 1)
        _ = a.handle(.review(shotID: shot, decision: .deleted, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: now)
        #expect(a.handle(.undoDelete(shotID: shot, expectedRevision: 1), operationID: OperationID(), actor: .subject, now: now.addingTimeInterval(11)).0 == .rejected(.undoExpired))
        _ = a.handle(.resumeWithoutInstructions(shotID: shot), operationID: OperationID(), actor: .subject, now: now)
        #expect(a.handle(.undoDelete(shotID: shot, expectedRevision: 1), operationID: OperationID(), actor: .subject, now: now).0 == .rejected(.undoExpired))
        #expect(a.state.phase == .ready)
    }

    @Test("End excludes unreviewed shots, dedupes, and freezes the manifest (ACC-34, ACC-58)")
    func endSession() {
        var a = makeAuthority()
        let s1 = capture(&a, number: 1)
        _ = a.handle(.review(shotID: s1, decision: .kept, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: now)
        _ = a.handle(.resumeWithoutInstructions(shotID: s1), operationID: OperationID(), actor: .subject, now: now)
        _ = capture(&a, number: 2)
        #expect(SessionCopy.endWarnings(a.state, captureInFlight: false) == ["1 unreviewed photo won't be kept."])
        let (o, e) = a.handle(.requestEnd, operationID: OperationID(), actor: .photographer, now: now)
        #expect(o == .accepted(sequence: 7) && e.count == 1)
        #expect(a.state.lifecycle == .ended)
        #expect(a.state.closure?.keptShotIDs == [s1])
        #expect(a.state.closure?.excludedUnreviewed == 1)
        let (o2, e2) = a.handle(.requestEnd, operationID: OperationID(), actor: .subject, now: now)
        #expect(o2 == .accepted(sequence: 7) && e2.isEmpty)
        let began6 = a.beginCapture()
        #expect(!began6)
    }

    @Test("Capture in flight when End commits is excluded and never added")
    func endDuringCapture() {
        var a = makeAuthority()
        let began7 = a.beginCapture()
        #expect(began7)
        _ = a.handle(.requestEnd, operationID: OperationID(), actor: .subject, now: now)
        #expect(a.state.closure?.captureInFlightExcluded == true)
        #expect(a.commitCapture(DemoScenario.shotRecord(DemoScenario.shots[0]), now: now) == nil)
        #expect(a.state.shots.isEmpty)
    }

    @Test("Replica applies events strictly in sequence and converges with the authority")
    func replica() throws {
        var a = makeAuthority()
        var replica = DemoScenario.initialState()
        let shot = capture(&a, number: 1)
        _ = a.handle(.review(shotID: shot, decision: .kept, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: now)
        let events = a.events(after: 0)
        #expect(throws: ApplyError.gap(expected: 1, got: 2)) { try replica.apply(events[1], receivedAt: now) }
        for e in events { try replica.apply(e, receivedAt: now) }
        #expect(throws: ApplyError.duplicate) { try replica.apply(events[0], receivedAt: now) }
        #expect(replica.shots == a.state.shots)
        #expect(replica.phase == a.state.phase)
        #expect(replica.keptShots.count == 1)
    }

    @Test("Instruction validation rejects stale revisions and invalid geometry (ACC-53)")
    func instructionValidation() {
        var a = makeAuthority()
        let shot = capture(&a, number: 1)
        _ = a.handle(.review(shotID: shot, decision: .kept, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: now)
        let plan = FramePlan(size: .reference, referenceAnchor: DemoScenario.referenceObservation.anchor, frame: DemoScenario.requestedFrame)
        var ins = plan.makeInstruction(id: InstructionID(), revision: 0, shot: a.state.currentShot!, observation: DemoScenario.referenceObservation, referenceRoll: 0)
        #expect(a.handle(.sendInstruction(ins), operationID: OperationID(), actor: .subject, now: now).0 == .rejected(.staleRevision))
        ins.revision = 2
        ins.frame.scale = 3
        #expect(a.handle(.sendInstruction(ins), operationID: OperationID(), actor: .subject, now: now).0 == .rejected(.invalidInstruction))
        ins.frame.scale = 0.65
        ins.referenceHash = "other"
        #expect(a.handle(.sendInstruction(ins), operationID: OperationID(), actor: .subject, now: now).0 == .rejected(.invalidInstruction))
    }

    @Test("Status copy derives from committed decisions")
    func copy() {
        var a = makeAuthority()
        let shot = capture(&a, number: 1)
        #expect(SessionCopy.photographerStatus(a.state, captureInFlight: false) == "Shot 1 sent · waiting for Jess")
        _ = a.handle(.review(shotID: shot, decision: .deleted, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: now)
        #expect(SessionCopy.photographerStatus(a.state, captureInFlight: false) == "Jess deleted Shot 1 · framing the next shot")
        #expect(SessionCopy.zoomDisabledReason(a.state) == "Waiting for Jess")
        #expect(SessionCopy.validatedName("  ") == nil)
        #expect(SessionCopy.validatedName(String(repeating: "a", count: 41)) == nil)
        #expect(SessionCopy.validatedName(" Jess ") == "Jess")
        #expect(SessionCopy.initials(for: "Jess Lee") == "JL")
    }

    @Test("Demo journal: exactly 3 kept of 7 with G1/G2/G3 times (ACC-36, ACC-61)")
    func demoJourney() {
        let state = DemoScenario.completedJourney()
        #expect(state.lifecycle == .ended)
        #expect(state.capturedCount == 7)
        #expect(state.keptShots.map(\.number) == [2, 4, 7])
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = DemoScenario.timeZone
        let hm = state.keptShots.map { (cal.component(.month, from: $0.capturedAt), cal.component(.day, from: $0.capturedAt), cal.component(.hour, from: $0.capturedAt), cal.component(.minute, from: $0.capturedAt)) }
        #expect(hm.map(\.2) == [17, 17, 17])
        #expect(hm.map(\.3) == [50, 52, 53])
        #expect(hm.allSatisfy { $0.0 == 10 && $0.1 == 31 })
    }
}
