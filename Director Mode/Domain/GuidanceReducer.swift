import Foundation

/// One fused measurement from the Photographer camera and motion sensors, canonical pixel space.
struct GuidanceMeasurement: Sendable, Equatable {
    /// Monotonic seconds when the camera frame was captured.
    var frameTime: Double
    /// Relative apparent magnification versus the reference observation (1 = same size).
    var magnification: Double?
    var anchor: Point2?
    /// Whether the person track is unambiguous and its landmarks are reliable.
    var subjectReliable: Bool
    /// Positive observability for apparent-scale change (stable corresponding torso landmarks).
    var scaleObservable: Bool
    /// Physical clockwise roll (radians) and its sample time; nil when gravity is not observable.
    var roll: Double?
    var rollTime: Double?
    /// Reason shown when the subject is not reliable.
    var subjectIssue: GuidanceIssue?
}

enum GuidanceIssue: String, Codable, Sendable {
    case findingSubject
    case holdSteady
    case multiplePeople
    case staleMeasurement
    case rollUnavailable
    case holdUpright
    case livePaused
}

struct GuidancePolicy: Sendable, Equatable {
    var scaleEnter = 0.03
    var scaleLeave = 0.05
    var aimEnter = 0.02
    var aimLeave = 0.035
    var rollEnter = radians(1.0)
    var rollLeave = radians(1.75)
    var dwell = 0.5
    var maxMeasurementAge = 0.2
    var maxMotionAge = 0.1
    var aimAxisHysteresis = 1.25
    var version = "guidance-policy-1"

    static let standard = GuidancePolicy()
}

enum AimAxis: String, Codable, Sendable { case horizontal, vertical }

struct DimensionStatus: Codable, Sendable, Equatable {
    var dimension: CueDimension
    var inBand: Bool
    var completed: Bool
    /// Scale: ratio − 1; Aim: dominant normalized error; Rotate: residual degrees (signed).
    var error: Double
}

/// Compact, latest-wins guidance state sent to the Subject at most 10 Hz.
struct GuidanceSnapshot: Codable, Sendable, Equatable {
    var instructionID: InstructionID
    var revision: UInt64
    var sequence: UInt64
    var dimensions: [CueDimension]
    var activeDimension: CueDimension?
    var completed: [CueDimension]
    var statuses: [DimensionStatus]
    var reliable: Bool
    var issue: GuidanceIssue?
    var allMatched: Bool
    var aimDirection: AimDirection?
    var rotateDegrees: Double?
    var stepCloser: Bool?
    /// Requested frame transformed into the current live image (canonical pixels), nil when unaligned.
    var liveFrame: FrameTransform?
    var imageSize: ImageSize
    var frameTime: Double

    var stepNumber: Int {
        guard let active = activeDimension, let i = dimensions.firstIndex(of: active) else { return dimensions.count }
        return i + 1
    }

    var cueText: String {
        if allMatched { return "Matched · take the shot" }
        guard reliable else { return issue?.photographerText ?? "Can't confirm framing" }
        switch activeDimension {
        case .distance: return stepCloser == false ? "Step back" : "Step closer"
        case .aim: return aimDirection?.label ?? "Aim"
        case .rotate:
            let deg = max(1, Int(abs(rotateDegrees ?? 0).rounded()))
            return (rotateDegrees ?? 0) >= 0 ? "Rotate right \(deg)°" : "Rotate left \(deg)°"
        case nil: return "Hold steady"
        }
    }
}

extension GuidanceIssue {
    var photographerText: String {
        switch self {
        case .findingSubject: "Finding your subject…"
        case .holdSteady: "Hold steady"
        case .multiplePeople: "Hold steady · more than one person"
        case .staleMeasurement: "Hold still to check"
        case .rollUnavailable: "Hold the phone upright"
        case .holdUpright: "Hold both phones upright"
        case .livePaused: "Live view paused"
        }
    }
}

/// Pure, deterministic cue reducer (§14). Time is injected; nothing here sleeps or reads a clock.
struct GuidanceReducer: Sendable {
    let instruction: Instruction
    var policy: GuidancePolicy = .standard

    struct State: Sendable, Equatable {
        var completed: Set<CueDimension> = []
        var inBand: [CueDimension: Bool] = [:]
        var stepDwellStart: Double?
        var allInBandSince: Double?
        var allMatched = false
        var aimAxis: AimAxis?
        var sequence: UInt64 = 0
        /// Last aligned target geometry, kept as a dimmed guide while evidence is missing (§14.4).
        var lastLiveFrame: FrameTransform?
        /// Last measured corrections, shown dimmed while evidence is missing instead of invented defaults.
        var lastAimDirection: AimDirection?
        var lastRotateDegrees: Double?
        var lastStepCloser: Bool?
    }

    func initialState() -> State { State() }

    func reduce(_ state: State, measurement m: GuidanceMeasurement, now: Double) -> (State, GuidanceSnapshot) {
        var s = state
        s.sequence += 1
        let dims = instruction.dimensions
        let size = instruction.imageSize
        let needsRoll = dims.contains(.rotate)

        var issue: GuidanceIssue?
        if now - m.frameTime > policy.maxMeasurementAge {
            issue = .staleMeasurement
        } else if !m.subjectReliable || m.anchor == nil {
            issue = m.subjectIssue ?? .findingSubject
        } else if dims.contains(.distance) && (!m.scaleObservable || m.magnification == nil) {
            issue = .holdSteady
        } else if needsRoll {
            if m.roll == nil {
                issue = .rollUnavailable
            } else if let rt = m.rollTime, abs(m.frameTime - rt) > policy.maxMotionAge {
                issue = .staleMeasurement
            }
        }

        let currentRoll = m.roll ?? instruction.referenceRoll
        var statuses: [DimensionStatus] = []
        var aimDirection: AimDirection?
        var rotateResidual: Double?
        var stepCloser: Bool?

        if issue == nil, let anchor = m.anchor {
            for dim in dims {
                // A completed step keeps the wider leave band, even after a brief tracking dropout.
                let was = (s.inBand[dim] ?? false) || s.completed.contains(dim)
                var inBand = false
                var errorValue = 0.0
                switch dim {
                case .distance:
                    let ratio = (m.magnification ?? 1) / instruction.targetScale
                    errorValue = ratio - 1
                    let e = abs(errorValue)
                    inBand = was ? e <= policy.scaleLeave : e <= policy.scaleEnter
                    stepCloser = ratio < 1
                case .aim:
                    let remaining = needsRoll ? wrapAngle(instruction.targetRoll - currentRoll) : 0
                    let aimNow = size.center + (instruction.targetAnchor - size.center).rotated(by: remaining)
                    let e = anchor - aimNow
                    let ex = e.x / size.width, ey = e.y / size.height
                    if was {
                        inBand = abs(ex) <= policy.aimLeave && abs(ey) <= policy.aimLeave
                    } else {
                        inBand = abs(ex) <= policy.aimEnter && abs(ey) <= policy.aimEnter
                    }
                    var axis = Self.dominantAxis(ex: ex, ey: ey, current: s.aimAxis, hysteresis: policy.aimAxisHysteresis)
                    // Never keep pointing along an axis that is already in band while the other isn't.
                    let band = was ? policy.aimLeave : policy.aimEnter
                    if axis == .vertical, abs(ey) <= band, abs(ex) > band { axis = .horizontal }
                    if axis == .horizontal, abs(ex) <= band, abs(ey) > band { axis = .vertical }
                    s.aimAxis = axis
                    if axis == .vertical {
                        errorValue = ey
                        aimDirection = ey < 0 ? .up : .down
                    } else {
                        errorValue = ex
                        aimDirection = ex < 0 ? .left : .right
                    }
                case .rotate:
                    let residual = wrapAngle(instruction.targetRoll - currentRoll)
                    errorValue = degrees(residual)
                    rotateResidual = errorValue
                    inBand = was ? abs(residual) <= policy.rollLeave : abs(residual) <= policy.rollEnter
                }
                s.inBand[dim] = inBand
                statuses.append(DimensionStatus(dimension: dim, inBand: inBand, completed: false, error: errorValue))
            }

            // Return to the earliest completed dimension that left its band.
            if let regressed = dims.first(where: { s.completed.contains($0) && s.inBand[$0] != true }) {
                let idx = dims.firstIndex(of: regressed)!
                for d in dims[idx...] { s.completed.remove(d) }
                s.stepDwellStart = nil
            }

            if let active = dims.first(where: { !s.completed.contains($0) }) {
                if s.inBand[active] == true {
                    let start = s.stepDwellStart ?? m.frameTime
                    s.stepDwellStart = start
                    if m.frameTime - start >= policy.dwell {
                        s.completed.insert(active)
                        s.stepDwellStart = nil
                    }
                } else {
                    s.stepDwellStart = nil
                }
            }

            let allInBand = !dims.isEmpty && dims.allSatisfy { s.inBand[$0] == true }
            if allInBand {
                s.allInBandSince = s.allInBandSince ?? m.frameTime
            } else {
                s.allInBandSince = nil
            }
            s.allMatched = allInBand && s.completed.count == dims.count
                && (m.frameTime - (s.allInBandSince ?? m.frameTime)) >= policy.dwell
        } else {
            // Loss of reliable evidence revokes readiness immediately and pauses progression.
            s.inBand = [:]
            s.stepDwellStart = nil
            s.allInBandSince = nil
            s.allMatched = false
            statuses = dims.map { DimensionStatus(dimension: $0, inBand: false, completed: false, error: 0) }
        }

        statuses = statuses.map { var st = $0; st.completed = s.completed.contains($0.dimension); return st }
        let alignedFrame = issue == nil ? liveFrame(measurement: m, roll: currentRoll) : nil
        if let alignedFrame { s.lastLiveFrame = alignedFrame }
        if issue == nil {
            s.lastAimDirection = aimDirection ?? s.lastAimDirection
            s.lastRotateDegrees = rotateResidual ?? s.lastRotateDegrees
            s.lastStepCloser = stepCloser ?? s.lastStepCloser
        } else {
            aimDirection = s.lastAimDirection
            rotateResidual = s.lastRotateDegrees
            stepCloser = s.lastStepCloser
        }
        let active = s.allMatched ? nil : dims.first(where: { !s.completed.contains($0) })

        let snapshot = GuidanceSnapshot(
            instructionID: instruction.id,
            revision: instruction.revision,
            sequence: s.sequence,
            dimensions: dims,
            activeDimension: active,
            completed: dims.filter { s.completed.contains($0) },
            statuses: statuses,
            reliable: issue == nil,
            issue: issue,
            allMatched: s.allMatched,
            aimDirection: aimDirection,
            rotateDegrees: rotateResidual,
            stepCloser: stepCloser,
            liveFrame: alignedFrame ?? s.lastLiveFrame,
            imageSize: size,
            frameTime: m.frameTime
        )
        return (s, snapshot)
    }

    static func dominantAxis(ex: Double, ey: Double, current: AimAxis?, hysteresis: Double) -> AimAxis {
        let ax = abs(ex), ay = abs(ey)
        switch current {
        case .vertical?: return ax > ay * hysteresis ? .horizontal : .vertical
        case .horizontal?: return ay > ax * hysteresis ? .vertical : .horizontal
        case nil: return ay >= ax ? .vertical : .horizontal
        }
    }

    /// Requested frame mapped into the live image: T(p) = A_obs + m·R(−Δφ)·(p − A₀).
    /// At a full match this equals the canonical image bounds.
    func liveFrame(measurement m: GuidanceMeasurement, roll: Double) -> FrameTransform? {
        guard let anchor = m.anchor else { return nil }
        let k = instruction.dimensions.contains(.distance) ? (m.magnification ?? 1) : 1
        let deltaRoll = instruction.dimensions.contains(.rotate) ? wrapAngle(roll - instruction.referenceRoll) : 0
        let a0 = instruction.referenceObservation.anchor
        let center = anchor + (instruction.frame.center - a0).rotated(by: -deltaRoll) * k
        let effectiveScale = instruction.frame.scale * k
        let theta = instruction.frame.theta - deltaRoll
        guard center.isFinite, effectiveScale.isFinite, effectiveScale > 0 else { return nil }
        return FrameTransform(center: center, scale: effectiveScale, theta: theta)
    }
}
