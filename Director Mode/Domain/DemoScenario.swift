#if DIRECTOR_DEMO
import Foundation

/// Deterministic Oct 31, 2026 rooftop scenario (§17.2). Demo/test builds only.
enum DemoScenario {
    static let timeZone = TimeZone(identifier: "America/New_York")!
    static let jess = Participant(peerID: PeerID(UUID(uuidString: "00000000-0000-4000-8000-00000000a001")!), name: "Jess", role: .subject)
    static let tom = Participant(peerID: PeerID(UUID(uuidString: "00000000-0000-4000-8000-00000000a002")!), name: "Tom", role: .photographer)
    static let sessionID = SessionID(UUID(uuidString: "00000000-0000-4000-8000-0000000000d1")!)
    static let cameraConfiguration = CameraConfigurationID(UUID(uuidString: "00000000-0000-4000-8000-0000000000c1")!)
    static let imageSize = ImageSize.reference

    /// Reference subject anchor from the §13.4 fixture.
    static let referenceObservation = SubjectObservation(
        anchor: Point2(x: 375, y: 430),
        size: 220,
        head: Point2(x: 375, y: 300),
        bodyBounds: Rect2(minX: 290, minY: 260, maxX: 460, maxY: 900),
        quality: 0.9
    )

    /// The hi-fi request: Step closer → Aim up → Rotate right 4°.
    static let requestedFrame = FrameTransform(center: Point2(x: 375, y: 275), scale: 0.65, theta: radians(4))

    static func date(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        var c = DateComponents()
        c.year = 2026; c.month = 10; c.day = 31; c.hour = hour; c.minute = minute; c.second = second
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: c)!
    }

    struct ShotFixture: Sendable {
        var number: Int
        var capturedAt: Date
        var decision: ReviewDisposition
        var assetName: String
    }

    static let shots: [ShotFixture] = [
        ShotFixture(number: 1, capturedAt: date(17, 49), decision: .deleted, assetName: "demo-wide-tilted"),
        ShotFixture(number: 2, capturedAt: date(17, 50), decision: .kept, assetName: "demo-g1"),
        ShotFixture(number: 3, capturedAt: date(17, 51), decision: .deleted, assetName: "demo-wide-tilted"),
        ShotFixture(number: 4, capturedAt: date(17, 52), decision: .kept, assetName: "demo-g2"),
        ShotFixture(number: 5, capturedAt: date(17, 52, 20), decision: .deleted, assetName: "demo-wide-tilted"),
        ShotFixture(number: 6, capturedAt: date(17, 52, 40), decision: .deleted, assetName: "demo-wide-tilted"),
        ShotFixture(number: 7, capturedAt: date(17, 53), decision: .kept, assetName: "demo-g3"),
    ]

    static func shotID(_ number: Int) -> ShotID {
        ShotID(UUID(uuidString: String(format: "00000000-0000-4000-8000-0000000005%02d", number))!)
    }

    static func assetID(_ number: Int, kind: MediaKind) -> AssetID {
        let prefix = kind == .original ? "6" : "7"
        return AssetID(UUID(uuidString: String(format: "00000000-0000-4000-8000-00000000%@%03d", prefix, number))!)
    }

    static func shotRecord(_ fixture: ShotFixture, outcome: GuidanceOutcome = .undirected) -> ShotRecord {
        func media(_ kind: MediaKind) -> MediaDescriptor {
            MediaDescriptor(assetID: assetID(fixture.number, kind: kind), kind: kind, byteCount: 0,
                            sha256: "demo-\(fixture.assetName)-\(fixture.number)", uti: "public.jpeg",
                            pixelWidth: Int(imageSize.width), pixelHeight: Int(imageSize.height))
        }
        return ShotRecord(
            id: shotID(fixture.number), number: fixture.number, capturedAt: fixture.capturedAt,
            decision: .unreviewed, decisionRevision: 0, guidanceOutcome: outcome, instructionID: nil,
            cameraConfigurationID: cameraConfiguration, original: media(.original), review: media(.review),
            referenceObservation: referenceObservation, referenceRoll: 0
        )
    }

    static func initialState() -> SessionState {
        SessionState(sessionID: sessionID, photographer: tom, subject: jess, startedAt: date(17, 47))
    }

    /// Runs the complete seven-shot journal through the real authority and returns the final state.
    static func completedJourney() -> SessionState {
        var authority = SessionAuthority(state: initialState())
        for fixture in shots {
            _ = authority.beginCapture()
            _ = authority.commitCapture(shotRecord(fixture), now: fixture.capturedAt)
            _ = authority.markReviewAvailable(shotID(fixture.number), now: fixture.capturedAt)
            let rev = authority.state.currentShot?.decisionRevision ?? 0
            _ = authority.handle(.review(shotID: shotID(fixture.number), decision: fixture.decision, expectedRevision: rev),
                                 operationID: OperationID(), actor: .subject, now: fixture.capturedAt)
            _ = authority.handle(.resumeWithoutInstructions(shotID: shotID(fixture.number)),
                                 operationID: OperationID(), actor: .subject, now: fixture.capturedAt)
        }
        _ = authority.handle(.requestEnd, operationID: OperationID(), actor: .subject, now: date(17, 54))
        return authority.state
    }

    struct HistoryFixture: Sendable {
        var partner: String
        var date: Date
        var kept: Int
        var captured: Int
    }

    static let history: [HistoryFixture] = [
        HistoryFixture(partner: "Tom", date: date(17, 47), kept: 3, captured: 7),
        HistoryFixture(partner: "Priya", date: {
            var c = DateComponents(); c.year = 2026; c.month = 10; c.day = 24; c.hour = 16
            var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
            return cal.date(from: c)!
        }(), kept: 5, captured: 9),
        HistoryFixture(partner: "Marcus", date: {
            var c = DateComponents(); c.year = 2026; c.month = 9; c.day = 30; c.hour = 12
            var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
            return cal.date(from: c)!
        }(), kept: 2, captured: 4),
    ]
}
#endif
