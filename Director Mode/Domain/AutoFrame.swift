import Foundation

/// A detected person in canonical reference-image pixels.
struct PersonCandidate: Sendable, Equatable, Identifiable {
    var id: Int
    var observation: SubjectObservation
}

enum AutoFrameResult: Sendable, Equatable {
    case frame(FrameTransform)
    case chooseCandidate([PersonCandidate])
    case noPerson
}

/// Deterministic on-device Auto-frame heuristic (§13.3), algorithm version 1.
///
/// Rules, frozen for fixtures:
/// - minimum candidate quality 0.3; more than one adequate candidate requires an explicit tap;
/// - horizontal center on the torso anchor;
/// - with a visible head, place the head on the upper third line; otherwise place the anchor at 45% height;
/// - scale so the visible body bounds plus a 10% margin fit, clamped to the editor bounds;
/// - roll is only suggested from reliable horizon evidence, which v1 does not estimate, so θ = 0.
enum AutoFrame {
    static let algorithmVersion = "autoframe-1"
    static let minimumQuality = 0.3

    static func suggest(candidates: [PersonCandidate], selected: Int? = nil, size: ImageSize, bounds: EditorBounds = .standard) -> AutoFrameResult {
        let adequate = candidates.filter { $0.observation.quality >= minimumQuality }
        guard !adequate.isEmpty else { return .noPerson }
        let person: PersonCandidate
        if let selected, let match = adequate.first(where: { $0.id == selected }) {
            person = match
        } else if adequate.count == 1 {
            person = adequate[0]
        } else {
            return .chooseCandidate(adequate)
        }
        return .frame(frame(for: person.observation, size: size, bounds: bounds))
    }

    static func frame(for obs: SubjectObservation, size: ImageSize, bounds: EditorBounds = .standard) -> FrameTransform {
        // Scale: fit body bounds with margin; fall back to a torso-proportional estimate.
        var scale = 1.0
        if let body = obs.bodyBounds, body.width > 0, body.height > 0 {
            let needW = body.width * 1.2 / size.width
            let needH = body.height * 1.2 / size.height
            scale = max(needW, needH)
        } else if obs.size > 0 {
            scale = obs.size * 3.2 / size.height
        }
        scale = min(max(scale, bounds.minScale), 1.0)

        let frameW = size.width * scale, frameH = size.height * scale
        let cx = obs.anchor.x
        var cy: Double
        if let head = obs.head {
            // Head on the upper third line of the new frame.
            cy = head.y + frameH * (0.5 - 1.0 / 3.0)
        } else {
            cy = obs.anchor.y + frameH * (0.5 - 0.45)
        }
        if let body = obs.bodyBounds {
            // Keep visible extremities inside when possible; conservative centered fit otherwise.
            let top = cy - frameH / 2, bottom = cy + frameH / 2
            if body.maxY > bottom && body.minY > top { cy += min(body.maxY - bottom, body.minY - top) }
        }
        _ = frameW
        let candidate = FrameTransform(center: Point2(x: cx, y: cy), scale: scale, theta: 0)
        return FrameGeometry.clamped(candidate, in: size, bounds: bounds)
    }
}
