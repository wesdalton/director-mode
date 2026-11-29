import Foundation
import Testing
@testable import DirectorDomain

@Suite("Replication: Undo window")
struct ReplicationTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func deletedShot() -> SessionAuthority {
        var a = SessionAuthority(state: DemoScenario.initialState())
        _ = a.beginCapture()
        let shot = DemoScenario.shotRecord(DemoScenario.shots[0])
        _ = a.commitCapture(shot, now: t0)
        _ = a.markReviewAvailable(shot.id, now: t0)
        _ = a.handle(.review(shotID: shot.id, decision: .deleted, expectedRevision: 0), operationID: OperationID(), actor: .subject, now: t0)
        return a
    }

    @Test("A late replay carries only the Undo time that is left (SM-3)")
    func lateReplay() throws {
        let a = deletedShot()
        var replica = DemoScenario.initialState()
        let replayAt = t0.addingTimeInterval(7)
        for e in a.replayEvents(after: 0, now: replayAt) { try replica.apply(e, receivedAt: replayAt) }
        let deadline = try #require(replica.undoDeadline)
        #expect(abs(deadline.timeIntervalSince(replayAt) - 3) < 0.01)
        #expect(replica.canUndo(replica.currentShot!.id, now: replayAt.addingTimeInterval(2)))
        #expect(!replica.canUndo(replica.currentShot!.id, now: replayAt.addingTimeInterval(4)))
    }

    @Test("A replay after the window offers no Undo at all")
    func expiredReplay() throws {
        let a = deletedShot()
        var replica = DemoScenario.initialState()
        let replayAt = t0.addingTimeInterval(25)
        for e in a.replayEvents(after: 0, now: replayAt) { try replica.apply(e, receivedAt: replayAt) }
        #expect(replica.undoDeadline == nil)
        #expect(!replica.canUndo(replica.currentShot!.id, now: replayAt))
    }

    @Test("Snapshots send remaining Undo seconds, not the authority's clock")
    func snapshotRemaining() {
        let a = deletedShot()
        let snap = a.snapshot(now: t0.addingTimeInterval(4))
        #expect(snap.undoDeadline == nil)
        #expect(abs((snap.undoRemaining ?? 0) - 6) < 0.01)
        #expect(a.snapshot(now: t0.addingTimeInterval(11)).undoRemaining == nil)
    }
}
