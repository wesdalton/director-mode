import Foundation

enum SessionRole: String, Codable, Sendable, CaseIterable, Identifiable {
    case subject, photographer

    var id: String { rawValue }
    var complement: SessionRole { self == .subject ? .photographer : .subject }
    var title: String { self == .subject ? "Subject" : "Photographer" }
}

enum ReviewDisposition: String, Codable, Sendable {
    case unreviewed, kept, deleted
}

enum CueDimension: String, Codable, Sendable, CaseIterable, Comparable {
    case distance, aim, rotate

    private var order: Int {
        switch self {
        case .distance: 0
        case .aim: 1
        case .rotate: 2
        }
    }

    static func < (lhs: CueDimension, rhs: CueDimension) -> Bool { lhs.order < rhs.order }
}

enum SaveDestination: String, Codable, Sendable, CaseIterable, Identifiable {
    case bothPhones, thisPhone

    var id: String { rawValue }
    var title: String { self == .bothPhones ? "Both phones" : "This phone" }
}

enum GuidanceOutcome: String, Codable, Sendable {
    /// Captured with no active instruction.
    case undirected
    /// Captured while every requested constraint was freshly matched.
    case matched
    /// Captured while an instruction was active but not fully matched.
    case capturedEarly
}

enum CaptureCyclePhase: String, Codable, Sendable {
    case ready, capturing, deliveringReview, awaitingDecision, editingNextFrame, guiding
}

enum SessionLifecycle: String, Codable, Sendable {
    case active, ended
}

/// Reference measurements derived from a captured still, in canonical pixel space.
struct SubjectObservation: Codable, Sendable, Equatable {
    /// Robust torso anchor A₀.
    var anchor: Point2
    /// Apparent size descriptor (torso length in pixels). Relative magnification compares against this.
    var size: Double
    /// Head point if visible.
    var head: Point2?
    /// Bounding box of visible body landmarks.
    var bodyBounds: Rect2?
    /// Detector quality in 0...1. Calibrated thresholds live in the guidance policy, not here.
    var quality: Double
}

struct ShotRecord: Codable, Sendable, Equatable, Identifiable {
    var id: ShotID
    var number: Int
    var capturedAt: Date
    var decision: ReviewDisposition
    var decisionRevision: UInt64
    var guidanceOutcome: GuidanceOutcome
    var instructionID: InstructionID?
    var cameraConfigurationID: CameraConfigurationID
    var original: MediaDescriptor
    var review: MediaDescriptor
    /// Reference observation measured by the Photographer from the still, if a person was found.
    var referenceObservation: SubjectObservation?
    /// Physical clockwise roll of the Photographer phone at capture, radians, if observable.
    var referenceRoll: Double?
}

enum MediaKind: String, Codable, Sendable {
    case original, review
}

struct MediaDescriptor: Codable, Sendable, Equatable, Hashable {
    var assetID: AssetID
    var kind: MediaKind
    var byteCount: Int
    var sha256: String
    var uti: String
    var pixelWidth: Int
    var pixelHeight: Int
}

/// An immutable framing instruction accepted by the authority.
struct Instruction: Codable, Sendable, Equatable {
    var id: InstructionID
    var revision: UInt64
    var referenceShotID: ShotID
    var referenceHash: String
    var cameraConfigurationID: CameraConfigurationID
    var imageSize: ImageSize
    var frame: FrameTransform
    var referenceObservation: SubjectObservation
    var referenceRoll: Double
    var dimensions: [CueDimension]
    var targetScale: Double
    var targetAnchor: Point2
    var targetRoll: Double
}

struct Participant: Codable, Sendable, Equatable {
    var peerID: PeerID
    var name: String
    var role: SessionRole
}
