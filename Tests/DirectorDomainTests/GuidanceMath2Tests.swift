import Foundation
import Testing
@testable import DirectorDomain

private let size = ImageSize.reference

@Suite("Guidance math round 2")
struct GuidanceMath2Tests {
    @Test("Aim chip names the live Aim-stage direction after stepping closer (GEO-1)")
    func chipMatchesLiveCue() {
        let plan = FramePlan(size: size, referenceAnchor: Point2(x: 375, y: 300),
                             frame: FrameTransform(center: Point2(x: 375, y: 450), scale: 0.5, theta: 0))
        // A* − A₀ points down, but after the 2× magnification the subject sits above the target: aim up.
        #expect(plan.anchorDisplacement.y < 0)
        #expect(plan.chips.map(\.text).contains("Aim up"))
        // Spec fixture is unchanged.
        let fixture = FramePlan(size: size, referenceAnchor: Point2(x: 375, y: 430), frame: DemoScenario.requestedFrame)
        #expect(fixture.chips.map(\.text) == ["Step closer", "Aim up", "Rotate right 4°"])
    }

    @Test("Send is refused when a step would need the subject outside the image (GEO-2)")
    func reachability() {
        let a0 = Point2(x: 150, y: 200)
        let theta = radians(15), s = 0.6
        let c = Point2(x: 272.717, y: 518.618)
        let plan = FramePlan(size: size, referenceAnchor: a0, frame: FrameTransform(center: c, scale: s, theta: theta))
        #expect(plan.reachability == .aimTargetOutside || plan.reachability == .lostWhileApproaching)
        let fixture = FramePlan(size: size, referenceAnchor: Point2(x: 375, y: 430), frame: DemoScenario.requestedFrame)
        #expect(fixture.reachability == .ok)
    }

    @Test("Rotating keeps the frame centre; clamping finds the exact fitting scale (GEO-6, GEO-7)")
    func rotationAndClamp() {
        let start = FrameTransform(center: Point2(x: 375, y: 300), scale: 1, theta: 0)
        let turned = FrameGeometry.rotated(start, to: radians(10), in: size)
        #expect(turned.center == start.center)
        #expect(FrameGeometry.isWithinBounds(turned, in: size))
        let clamped = FrameGeometry.clamped(FrameTransform(center: size.center, scale: 1.25, theta: radians(10)), in: size)
        let expected = 1050 / (750 * cos(radians(10)) + 1000 * sin(radians(10)))
        #expect(abs(clamped.scale - min(1.25, expected, 1400 / (750 * sin(radians(10)) + 1000 * cos(radians(10))))) < 1e-9)
        #expect(FrameGeometry.isWithinBounds(clamped, in: size))
    }

    @Test("While evidence is lost the last measured direction is kept, never an invented one (GEO-4)")
    func lastDirectionKept() {
        let plan = FramePlan(size: size, referenceAnchor: Point2(x: 375, y: 430),
                             frame: FrameTransform(center: Point2(x: 375, y: 420), scale: 1, theta: 0))
        let ins = plan.makeInstruction(id: InstructionID(), revision: 1, shot: DemoScenario.shotRecord(DemoScenario.shots[0]),
                                       observation: SubjectObservation(anchor: Point2(x: 375, y: 430), size: 100, head: nil, bodyBounds: nil, quality: 0.9),
                                       referenceRoll: 0)
        let reducer = GuidanceReducer(instruction: ins)
        let fresh = GuidanceMeasurement(frameTime: 0, magnification: nil, anchor: ins.targetAnchor + Point2(x: 0, y: 120),
                                        subjectReliable: true, scaleObservable: false, roll: 0, rollTime: 0, subjectIssue: nil)
        let (s1, first) = reducer.reduce(reducer.initialState(), measurement: fresh, now: 0)
        #expect(first.aimDirection == .down)
        var lost = fresh
        lost.frameTime = 0.1
        lost.subjectReliable = false
        let (_, dim) = reducer.reduce(s1, measurement: lost, now: 0.1)
        #expect(!dim.reliable && dim.aimDirection == .down)
        let (_, never) = reducer.reduce(reducer.initialState(), measurement: lost, now: 0.1)
        #expect(never.aimDirection == nil && never.rotateDegrees == nil)
    }

    @Test("Aim switches axis when the current one is already in band (GEO-5)")
    func axisSwitch() {
        let plan = FramePlan(size: size, referenceAnchor: Point2(x: 375, y: 430),
                             frame: FrameTransform(center: Point2(x: 375, y: 420), scale: 1, theta: 0))
        let ins = plan.makeInstruction(id: InstructionID(), revision: 1, shot: DemoScenario.shotRecord(DemoScenario.shots[0]),
                                       observation: SubjectObservation(anchor: Point2(x: 375, y: 430), size: 100, head: nil, bodyBounds: nil, quality: 0.9),
                                       referenceRoll: 0)
        let reducer = GuidanceReducer(instruction: ins)
        func m(_ dx: Double, _ dy: Double, _ t: Double) -> GuidanceMeasurement {
            GuidanceMeasurement(frameTime: t, magnification: nil, anchor: ins.targetAnchor + Point2(x: dx * 750, y: dy * 1000),
                                subjectReliable: true, scaleObservable: false, roll: 0, rollTime: t, subjectIssue: nil)
        }
        var (state, snap) = reducer.reduce(reducer.initialState(), measurement: m(0.01, 0.2, 0), now: 0)
        #expect(snap.aimDirection == .down)
        (state, snap) = reducer.reduce(state, measurement: m(0.022, 0.019, 0.1), now: 0.1)
        #expect(snap.aimDirection == .right)
    }
}
