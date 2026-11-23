import Foundation

/// A direction chip derived from the desired composition, never from the gesture's name.
struct DirectionChip: Sendable, Equatable, Identifiable {
    var dimension: CueDimension
    var text: String
    var id: CueDimension { dimension }
}

enum AimDirection: String, Codable, Sendable {
    case up, down, left, right

    var label: String { "Aim \(rawValue)" }
}

enum RemovalError: Error, Equatable {
    case outOfBounds
    case notRequested
}

/// Pure planning from a frame draft: requested dimensions, chip labels and atomic chip removal (§13.2).
struct FramePlan: Sendable, Equatable {
    var size: ImageSize
    var referenceAnchor: Point2
    var frame: FrameTransform
    var deadbands: Deadbands = .standard
    var bounds: EditorBounds = .standard

    var targetScale: Double { 1 / frame.scale }
    var targetAnchor: Point2 { FrameGeometry.targetAnchor(for: referenceAnchor, frame: frame, in: size) }

    /// Normalized displacement the subject must make inside the image: A* − A₀.
    var anchorDisplacement: Point2 {
        let d = targetAnchor - referenceAnchor
        return Point2(x: d.x / size.width, y: d.y / size.height)
    }

    var requestsDistance: Bool { abs(targetScale - 1) > deadbands.scale }
    var requestsAim: Bool {
        let d = anchorDisplacement
        return abs(d.x) > deadbands.placement || abs(d.y) > deadbands.placement
    }
    var requestsRotate: Bool { abs(frame.theta) > deadbands.rotation }

    var dimensions: [CueDimension] {
        var dims: [CueDimension] = []
        if requestsDistance { dims.append(.distance) }
        if requestsAim { dims.append(.aim) }
        if requestsRotate { dims.append(.rotate) }
        return dims
    }

    var hasMeaningfulChange: Bool { !dimensions.isEmpty }

    /// Subject moving down in the image means the camera must aim up; moving right means aim left.
    var aimDirections: [AimDirection] {
        let d = anchorDisplacement
        var result: [(AimDirection, Double)] = []
        if abs(d.y) > deadbands.placement { result.append((d.y > 0 ? .up : .down, abs(d.y))) }
        if abs(d.x) > deadbands.placement { result.append((d.x > 0 ? .left : .right, abs(d.x))) }
        return result.sorted { $0.1 > $1.1 }.map(\.0)
    }

    var chips: [DirectionChip] {
        dimensions.map { dim in
            switch dim {
            case .distance:
                DirectionChip(dimension: .distance, text: targetScale > 1 ? "Step closer" : "Step back")
            case .aim:
                DirectionChip(dimension: .aim, text: Self.aimText(aimDirections))
            case .rotate:
                DirectionChip(dimension: .rotate, text: Self.rotateText(frame.theta))
            }
        }
    }

    /// One chip names the dominant axis, matching the live cue; the matcher still checks both axes.
    static func aimText(_ directions: [AimDirection]) -> String {
        directions.first?.label ?? "Aim"
    }

    static func rotateText(_ theta: Double) -> String {
        let deg = max(1, Int(abs(degrees(theta)).rounded()))
        return theta > 0 ? "Rotate right \(deg)°" : "Rotate left \(deg)°"
    }

    /// Remove one requested dimension while preserving the others, solving the frame center (§13.2).
    func removing(_ dimension: CueDimension) -> Result<FrameTransform, RemovalError> {
        guard dimensions.contains(dimension) else { return .failure(.notRequested) }
        let aStar = targetAnchor
        let sNew: Double, thetaNew: Double, preserved: Point2
        switch dimension {
        case .distance:
            sNew = 1; thetaNew = frame.theta; preserved = aStar
        case .rotate:
            sNew = frame.scale; thetaNew = 0; preserved = aStar
        case .aim:
            sNew = frame.scale; thetaNew = frame.theta; preserved = referenceAnchor
        }
        let center = FrameGeometry.solveCenter(referenceAnchor: referenceAnchor, desiredAnchor: preserved, scale: sNew, theta: thetaNew, in: size)
        let candidate = FrameTransform(center: center, scale: sNew, theta: thetaNew)
        guard FrameGeometry.isWithinBounds(candidate, in: size, bounds: bounds) else { return .failure(.outOfBounds) }
        return .success(candidate)
    }

    /// Build the immutable instruction values for Send.
    func makeInstruction(id: InstructionID, revision: UInt64, shot: ShotRecord, observation: SubjectObservation, referenceRoll: Double) -> Instruction {
        Instruction(
            id: id,
            revision: revision,
            referenceShotID: shot.id,
            referenceHash: shot.original.sha256,
            cameraConfigurationID: shot.cameraConfigurationID,
            imageSize: size,
            frame: frame,
            referenceObservation: observation,
            referenceRoll: referenceRoll,
            dimensions: dimensions,
            targetScale: targetScale,
            targetAnchor: targetAnchor,
            targetRoll: wrapAngle(referenceRoll + frame.theta)
        )
    }
}
