import Foundation
import Testing
@testable import DirectorDomain

private let size = ImageSize.reference
private let a0 = Point2(x: 375, y: 430)

private func instruction(_ frame: FrameTransform, referenceRoll: Double = 0) -> Instruction {
    let plan = FramePlan(size: size, referenceAnchor: a0, frame: frame)
    let obs = SubjectObservation(anchor: a0, size: 200, head: nil, bodyBounds: nil, quality: 0.9)
    let shot = DemoScenario.shotRecord(DemoScenario.shots[0])
    return plan.makeInstruction(id: InstructionID(), revision: 1, shot: shot, observation: obs, referenceRoll: referenceRoll)
}

private func matching(_ ins: Instruction, t: Double, scaleFactor: Double = 1, anchorOffset: Point2 = .zero, rollOffset: Double = 0) -> GuidanceMeasurement {
    GuidanceMeasurement(frameTime: t, magnification: ins.targetScale * scaleFactor, anchor: ins.targetAnchor + anchorOffset,
                        subjectReliable: true, scaleObservable: true, roll: ins.targetRoll + rollOffset, rollTime: t, subjectIssue: nil)
}

@Suite("Guidance reducer §14")
struct GuidanceTests {
    let fixture = instruction(DemoScenario.requestedFrame)

    @Test("Order Distance → Aim → Rotate with 500 ms dwell per step; no instant match (ACC-25, ACC-27)")
    func progression() {
        let reducer = GuidanceReducer(instruction: fixture)
        var state = reducer.initialState()
        var snaps: [Int: GuidanceSnapshot] = [:]
        for i in 0...25 {
            let t = Double(i) / 10
            let (s, snap) = reducer.reduce(state, measurement: matching(fixture, t: t), now: t)
            state = s
            snaps[i] = snap
        }
        #expect(snaps[0]!.allMatched == false)
        #expect(snaps[0]!.activeDimension == .distance)
        #expect(snaps[4]!.completed.isEmpty)
        #expect(snaps[5]!.completed == [.distance])
        #expect(snaps[5]!.activeDimension == .aim)
        // Each step holds its own 500 ms dwell after the previous step advances.
        #expect(snaps[10]!.completed == [.distance])
        #expect(snaps[11]!.completed == [.distance, .aim])
        #expect(snaps[16]!.allMatched == false)
        #expect(snaps[17]!.allMatched == true)
        #expect(snaps[17]!.cueText == "Matched · take the shot")
    }

    @Test("Live target frame equals the image bounds at a full match")
    func liveFrameAtMatch() {
        let reducer = GuidanceReducer(instruction: fixture)
        let (_, snap) = reducer.reduce(reducer.initialState(), measurement: matching(fixture, t: 0), now: 0)
        let f = snap.liveFrame!
        #expect(abs(f.center.x - 375) < 1e-6 && abs(f.center.y - 500) < 1e-6)
        #expect(abs(f.scale - 1) < 1e-9)
        #expect(abs(f.theta) < 1e-9)
    }

    @Test("Regression returns to the earliest violated dimension and revokes green")
    func regression() {
        let reducer = GuidanceReducer(instruction: fixture)
        var state = reducer.initialState()
        for i in 0...20 { state = reducer.reduce(state, measurement: matching(fixture, t: Double(i) / 10), now: Double(i) / 10).0 }
        #expect(state.allMatched)
        let (s2, snap) = reducer.reduce(state, measurement: matching(fixture, t: 2.1, scaleFactor: 0.9), now: 2.1)
        #expect(!s2.allMatched)
        #expect(snap.activeDimension == .distance)
        #expect(snap.completed.isEmpty)
        #expect(snap.cueText == "Step closer")
    }

    @Test("Stale or lost evidence revokes readiness immediately (ACC-26)")
    func staleAndLost() {
        let reducer = GuidanceReducer(instruction: fixture)
        var state = reducer.initialState()
        for i in 0...20 { state = reducer.reduce(state, measurement: matching(fixture, t: Double(i) / 10), now: Double(i) / 10).0 }
        #expect(state.allMatched)
        let (stale, staleSnap) = reducer.reduce(state, measurement: matching(fixture, t: 2.0), now: 2.5)
        #expect(!stale.allMatched && !staleSnap.reliable && staleSnap.issue == .staleMeasurement)
        var lost = matching(fixture, t: 2.6)
        lost.subjectReliable = false
        lost.subjectIssue = .findingSubject
        let (_, lostSnap) = reducer.reduce(state, measurement: lost, now: 2.6)
        // Last geometry stays as a dimmed (unreliable) guide, never as green.
        #expect(!lostSnap.allMatched && lostSnap.issue == .findingSubject && !lostSnap.reliable && lostSnap.liveFrame != nil)
        var noScale = matching(fixture, t: 2.7)
        noScale.scaleObservable = false
        #expect(reducer.reduce(state, measurement: noScale, now: 2.7).1.allMatched == false)
    }

    @Test("Hysteresis: enter at 3% scale, leave beyond 5%")
    func hysteresis() {
        let reducer = GuidanceReducer(instruction: fixture)
        let (s0, snap0) = reducer.reduce(reducer.initialState(), measurement: matching(fixture, t: 0, scaleFactor: 1.04), now: 0)
        #expect(snap0.statuses.first { $0.dimension == .distance }?.inBand == false)
        var state = s0
        state = reducer.reduce(state, measurement: matching(fixture, t: 0.1, scaleFactor: 1.0), now: 0.1).0
        let (_, snap) = reducer.reduce(state, measurement: matching(fixture, t: 0.2, scaleFactor: 1.045), now: 0.2)
        #expect(snap.statuses.first { $0.dimension == .distance }?.inBand == true)
    }

    @Test("Aim-only plan with incidental roll compares to the final anchor (ACC-62)")
    func aimOnlyIgnoresRoll() {
        let frame = FrameTransform(center: Point2(x: 375, y: 420), scale: 1, theta: 0)
        let ins = instruction(frame)
        #expect(ins.dimensions == [.aim])
        let reducer = GuidanceReducer(instruction: ins)
        let m = GuidanceMeasurement(frameTime: 0, magnification: nil, anchor: ins.targetAnchor, subjectReliable: true,
                                    scaleObservable: false, roll: radians(6), rollTime: 0, subjectIssue: nil)
        let (_, snap) = reducer.reduce(reducer.initialState(), measurement: m, now: 0)
        #expect(snap.reliable)
        #expect(snap.statuses.first?.inBand == true)
    }

    @Test("Aim and rotate signs (ACC-23)")
    func signs() {
        let reducer = GuidanceReducer(instruction: fixture)
        // Distance satisfied; subject observed above the aim target → aim up.
        let up = matching(fixture, t: 0, anchorOffset: Point2(x: 0, y: -100), rollOffset: -radians(4))
        let snapUp = reducer.reduce(reducer.initialState(), measurement: up, now: 0).1
        #expect(snapUp.aimDirection == .up)
        let left = matching(fixture, t: 0, anchorOffset: Point2(x: -100, y: 0))
        #expect(reducer.reduce(reducer.initialState(), measurement: left, now: 0).1.aimDirection == .left)
        let rightRoll = matching(fixture, t: 0, rollOffset: -radians(3))
        #expect((reducer.reduce(reducer.initialState(), measurement: rightRoll, now: 0).1.rotateDegrees ?? 0) > 0)
        let leftRoll = matching(fixture, t: 0, rollOffset: radians(3))
        #expect((reducer.reduce(reducer.initialState(), measurement: leftRoll, now: 0).1.rotateDegrees ?? 0) < 0)
    }

    @Test("Cue subsets show accurate 1-of-N (ACC-24)")
    func subsets() {
        let rotateOnly = instruction(FrameTransform(center: size.center, scale: 1, theta: radians(5)), referenceRoll: 0)
        // Rotating about O with A₀ off-center moves A*, so Aim is requested too unless the center is solved.
        let center = FrameGeometry.solveCenter(referenceAnchor: a0, desiredAnchor: a0, scale: 1, theta: radians(5), in: size)
        let pureRotate = instruction(FrameTransform(center: center, scale: 1, theta: radians(5)))
        #expect(pureRotate.dimensions == [.rotate])
        #expect(rotateOnly.dimensions.contains(.rotate))
        let reducer = GuidanceReducer(instruction: pureRotate)
        let m = GuidanceMeasurement(frameTime: 0, magnification: nil, anchor: a0, subjectReliable: true, scaleObservable: false,
                                    roll: 0, rollTime: 0, subjectIssue: nil)
        let snap = reducer.reduce(reducer.initialState(), measurement: m, now: 0).1
        #expect(snap.dimensions.count == 1 && snap.stepNumber == 1)
        #expect(snap.cueText == "Rotate right 5°")
    }

    @Test("A one-sample dropout does not un-complete a step held inside its leave band")
    func dropoutKeepsCompletedStep() {
        let reducer = GuidanceReducer(instruction: fixture)
        var state = reducer.initialState()
        for i in 0...6 { state = reducer.reduce(state, measurement: matching(fixture, t: Double(i) / 10, scaleFactor: 1.0), now: Double(i) / 10).0 }
        #expect(state.completed.contains(.distance))
        state = reducer.reduce(state, measurement: matching(fixture, t: 0.7, scaleFactor: 1.04), now: 0.7).0
        var lost = matching(fixture, t: 0.8)
        lost.subjectReliable = false
        state = reducer.reduce(state, measurement: lost, now: 0.8).0
        let (after, snap) = reducer.reduce(state, measurement: matching(fixture, t: 0.9, scaleFactor: 1.04), now: 0.9)
        #expect(after.completed.contains(.distance))
        #expect(snap.activeDimension != .distance)
    }

    @Test("Aim axis hysteresis needs 25% dominance to switch")
    func axisHysteresis() {
        #expect(GuidanceReducer.dominantAxis(ex: 0.11, ey: 0.10, current: .vertical, hysteresis: 1.25) == .vertical)
        #expect(GuidanceReducer.dominantAxis(ex: 0.13, ey: 0.10, current: .vertical, hysteresis: 1.25) == .horizontal)
    }
}
