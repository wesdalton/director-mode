import Foundation
import Testing
@testable import DirectorDomain

@Suite("Trust boundaries")
struct TrustTests {
    @Test("Names drop control and bidi characters and collapse whitespace (SEC-14)")
    func names() {
        #expect(SessionCopy.validatedName("Tom\u{202E}moT") == "TommoT")
        #expect(SessionCopy.validatedName("  Jess \n Lee ") == "Jess Lee")
        #expect(SessionCopy.validatedName("\u{0007}\u{200B}") == nil)
        #expect(SessionCopy.validatedName(String(repeating: "x", count: 2000)) == nil)
    }

    @Test("Snapshots may only move the same session forward (SEC-11)")
    func snapshots() {
        let journey = DemoScenario.completedJourney()
        var start = DemoScenario.initialState()
        #expect(start.acceptsSnapshot(journey))
        var swapped = journey
        swapped.subject.name = "Mallory"
        #expect(!start.acceptsSnapshot(swapped))
        var reopened = journey
        reopened.lifecycle = .active
        #expect(!journey.acceptsSnapshot(reopened))
        var older = journey
        older.sequence = 1
        #expect(!journey.acceptsSnapshot(older))
        start.sequence = journey.sequence
        #expect(!start.acceptsSnapshot(journey))
    }

    @Test("Only recorded media is accepted; after End only kept shots (SEC-4, SM-4)")
    func media() {
        let ended = DemoScenario.completedJourney()
        let kept = ended.keptShots[0], deleted = ended.shots[0]
        #expect(ended.expectedMedia(shotID: kept.id, media: kept.original))
        #expect(!ended.expectedMedia(shotID: deleted.id, media: deleted.original))
        var forged = kept.original
        forged.sha256 = "other"
        #expect(!ended.expectedMedia(shotID: kept.id, media: forged))
    }

    @Test("Export requests must name kept assets with matching hashes (SEC-9)")
    func exports() {
        let ended = DemoScenario.completedJourney()
        let kept = ended.keptShots[0], deleted = ended.shots[0]
        let good = ExportItem(shotID: kept.id, assetID: kept.original.assetID, sha256: kept.original.sha256)
        #expect(ended.validExportItems([good]))
        #expect(!ended.validExportItems([good, good]))
        #expect(!ended.validExportItems([ExportItem(shotID: deleted.id, assetID: deleted.original.assetID, sha256: deleted.original.sha256)]))
        #expect(!ended.validExportItems([]))
    }
}
