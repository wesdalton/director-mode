import Foundation
import Testing
@testable import DirectorDomain

private let size = ImageSize.reference
private let a0 = Point2(x: 375, y: 430)
private let fixtureFrame = FrameTransform(center: Point2(x: 375, y: 275), scale: 0.65, theta: radians(4))

private func close(_ a: Double, _ b: Double, _ tol: Double = 1e-5) -> Bool { abs(a - b) <= tol }
private func close(_ a: Point2, _ b: Point2, _ tol: Double = 1e-5) -> Bool { close(a.x, b.x, tol) && close(a.y, b.y, tol) }

@Suite("Frame geometry §13")
struct GeometryTests {
    @Test("§13.4 fixture: corners, target scale and anchor (ACC-22)")
    func numericalFixture() {
        let corners = FrameGeometry.corners(of: fixtureFrame, in: size)
        let expected = [
            Point2(x: 154.514617, y: -66.211457),
            Point2(x: 640.827091, y: -32.205176),
            Point2(x: 595.485383, y: 616.211457),
            Point2(x: 109.172909, y: 582.205176),
        ]
        for (c, e) in zip(corners, expected) { #expect(close(c, e, 1e-5), "\(c) vs \(e)") }

        let plan = FramePlan(size: size, referenceAnchor: a0, frame: fixtureFrame)
        #expect(close(plan.targetScale, 1.53846153846, 1e-9))
        #expect(close(plan.targetAnchor, Point2(x: 391.634236, y: 737.880658), 1e-5))
        let n = size.normalized(plan.targetAnchor)
        #expect(close(n.x, 0.522178981, 1e-8))
        #expect(close(n.y, 0.737880658, 1e-8))
    }

    @Test("Pure magnification and aim-stage target before pending roll")
    func aimStageTarget() {
        let magnified = size.center + (a0 - size.center) * (1 / 0.65)
        #expect(close(magnified, Point2(x: 375, y: 392.307692), 1e-5))
        let plan = FramePlan(size: size, referenceAnchor: a0, frame: fixtureFrame)
        let aimNow = size.center + (plan.targetAnchor - size.center).rotated(by: radians(4))
        #expect(close(aimNow, Point2(x: 375, y: 738.461538), 1e-5))
        // Observed (magnified) subject is above the aim target → aim up.
        #expect(magnified.y < aimNow.y)
    }

    @Test("Fixture chips: Step closer → Aim up → Rotate right 4°")
    func fixtureChips() {
        let plan = FramePlan(size: size, referenceAnchor: a0, frame: fixtureFrame)
        #expect(plan.dimensions == [.distance, .aim, .rotate])
        #expect(plan.chips.map(\.text) == ["Step closer", "Aim up", "Rotate right 4°"])
    }

    @Test("Identity frame requests nothing; deadbands suppress tiny gestures")
    func deadbands() {
        #expect(FramePlan(size: size, referenceAnchor: a0, frame: .identity(for: size)).dimensions.isEmpty)
        var f = FrameTransform.identity(for: size)
        f.scale = 0.985
        f.theta = radians(0.5)
        f.center = FrameGeometry.solveCenter(referenceAnchor: a0, desiredAnchor: a0, scale: f.scale, theta: f.theta, in: size)
        #expect(FramePlan(size: size, referenceAnchor: a0, frame: f).dimensions.isEmpty)
    }

    @Test("Rotation sign and aim directions in all quadrants (ACC-23)")
    func directions() {
        let left = FrameTransform(center: size.center, scale: 1, theta: radians(-6))
        let planLeft = FramePlan(size: size, referenceAnchor: size.center, frame: left)
        #expect(planLeft.chips.map(\.text) == ["Rotate left 6°"])

        // Frame moved right → subject appears further left in next image → aim right.
        let movedRight = FrameTransform(center: Point2(x: 375 + 60, y: 500), scale: 1, theta: 0)
        #expect(FramePlan(size: size, referenceAnchor: size.center, frame: movedRight).aimDirections == [.right])
        let movedLeft = FrameTransform(center: Point2(x: 375 - 60, y: 500), scale: 1, theta: 0)
        #expect(FramePlan(size: size, referenceAnchor: size.center, frame: movedLeft).aimDirections == [.left])
        let movedUp = FrameTransform(center: Point2(x: 375, y: 500 - 80), scale: 1, theta: 0)
        #expect(FramePlan(size: size, referenceAnchor: size.center, frame: movedUp).aimDirections == [.up])
        let movedDown = FrameTransform(center: Point2(x: 375, y: 500 + 80), scale: 1, theta: 0)
        #expect(FramePlan(size: size, referenceAnchor: size.center, frame: movedDown).aimDirections == [.down])
        let bigger = FrameTransform(center: size.center, scale: 1.2, theta: 0)
        #expect(FramePlan(size: size, referenceAnchor: size.center, frame: bigger).chips.first?.text == "Step back")
    }

    @Test("Removing each direction preserves the others (ACC-19, ACC-63)")
    func removal() throws {
        let plan = FramePlan(size: size, referenceAnchor: a0, frame: fixtureFrame)
        // At s = 1 the fixture's aim target would push the rotated frame past the workspace, so it is rejected.
        #expect(plan.removing(.distance) == .failure(.outOfBounds))

        let mild = FrameTransform(center: Point2(x: 380, y: 470), scale: 0.85, theta: radians(3))
        let mildPlan = FramePlan(size: size, referenceAnchor: a0, frame: mild)
        let noScale = try mildPlan.removing(.distance).get()
        let p1 = FramePlan(size: size, referenceAnchor: a0, frame: noScale)
        #expect(close(noScale.scale, 1))
        #expect(close(p1.targetAnchor, mildPlan.targetAnchor, 1e-6))
        #expect(close(noScale.theta, mild.theta))
        #expect(!p1.dimensions.contains(.distance))

        let noRotate = try plan.removing(.rotate).get()
        let p2 = FramePlan(size: size, referenceAnchor: a0, frame: noRotate)
        #expect(close(noRotate.theta, 0))
        #expect(close(p2.targetAnchor, plan.targetAnchor, 1e-6))
        #expect(close(noRotate.scale, 0.65))
        #expect(p2.dimensions == [.distance, .aim])

        let noAim = try plan.removing(.aim).get()
        let p3 = FramePlan(size: size, referenceAnchor: a0, frame: noAim)
        #expect(close(p3.targetAnchor, a0, 1e-6))
        #expect(p3.dimensions == [.distance, .rotate])
    }

    @Test("Removal that would exceed bounds is rejected atomically")
    func removalOutOfBounds() {
        // Large aim offset at small scale: removing scale would push the frame beyond the workspace.
        let f = FrameTransform(center: Point2(x: 150, y: 200), scale: 0.5, theta: 0)
        let plan = FramePlan(size: size, referenceAnchor: Point2(x: 375, y: 500), frame: f)
        #expect(FrameGeometry.isWithinBounds(f, in: size))
        #expect(plan.removing(.distance) == .failure(.outOfBounds))
    }

    @Test("Clamping keeps scale, angle and corners in bounds; never NaN (ACC-17)")
    func clamping() {
        let wild = FrameTransform(center: Point2(x: 5000, y: -4000), scale: 9, theta: radians(80))
        let c = FrameGeometry.clamped(wild, in: size)
        #expect(FrameGeometry.isWithinBounds(c, in: size))
        let nan = FrameTransform(center: Point2(x: .nan, y: 0), scale: .nan, theta: .infinity)
        #expect(FrameGeometry.isWithinBounds(FrameGeometry.clamped(nan, in: size), in: size))
    }

    @Test("Corner resize keeps opposite corner fixed and 3:4 aspect")
    func cornerResize() {
        let start = FrameTransform(center: size.center, scale: 0.9, theta: radians(5))
        let before = FrameGeometry.corners(of: start, in: size)
        let target = before[0] + Point2(x: 40, y: 50)
        let resized = FrameGeometry.resized(start, cornerIndex: 0, dragTo: target, in: size)
        let after = FrameGeometry.corners(of: resized, in: size)
        #expect(close(after[2], before[2], 1e-6))
        #expect(resized.scale < start.scale)
        let w = (after[1] - after[0]).length, h = (after[3] - after[0]).length
        #expect(close(w / h, 0.75, 1e-9))
    }

    @Test("Rotating never changes scale; it stops at the largest angle that fits")
    func rotationKeepsScale() {
        let big = FrameTransform(center: size.center, scale: 1.25, theta: 0)
        let turned = FrameGeometry.rotated(big, to: radians(15), in: size)
        #expect(abs(turned.scale - 1.25) < 1e-9)
        #expect(turned.theta > 0 && turned.theta < radians(15))
        #expect(FrameGeometry.isWithinBounds(turned, in: size))
        let back = FrameGeometry.rotated(turned, to: 0, in: size)
        #expect(abs(back.scale - 1.25) < 1e-9 && abs(back.theta) < 1e-9)
        let small = FrameTransform(center: size.center, scale: 0.7, theta: 0)
        #expect(abs(FrameGeometry.rotated(small, to: radians(10), in: size).theta - radians(10)) < 1e-9)
    }

    @Test("map and unmap round trip on a non-square image")
    func roundTrip() {
        let p = Point2(x: 123.4, y: 876.5)
        let q = FrameGeometry.map(p, through: fixtureFrame, in: size)
        #expect(close(FrameGeometry.unmap(q, through: fixtureFrame, in: size), p, 1e-9))
    }

    @Test("Auto-frame: deterministic, editable, explicit failure and selection (ACC-21)")
    func autoFrame() {
        let obs = SubjectObservation(anchor: Point2(x: 300, y: 600), size: 200, head: Point2(x: 300, y: 450),
                                     bodyBounds: Rect2(minX: 220, minY: 400, maxX: 380, maxY: 900), quality: 0.8)
        let one = AutoFrame.suggest(candidates: [PersonCandidate(id: 0, observation: obs)], size: size)
        guard case .frame(let f) = one else { Issue.record("expected frame"); return }
        #expect(FrameGeometry.isWithinBounds(f, in: size))
        #expect(f.theta == 0)
        #expect(AutoFrame.suggest(candidates: [PersonCandidate(id: 0, observation: obs)], size: size) == one)
        #expect(AutoFrame.suggest(candidates: [], size: size) == .noPerson)
        let two = [PersonCandidate(id: 0, observation: obs), PersonCandidate(id: 1, observation: obs)]
        if case .chooseCandidate(let list) = AutoFrame.suggest(candidates: two, size: size) { #expect(list.count == 2) } else { Issue.record("expected selection") }
        if case .frame = AutoFrame.suggest(candidates: two, selected: 1, size: size) {} else { Issue.record("expected frame after tap") }
    }
}
