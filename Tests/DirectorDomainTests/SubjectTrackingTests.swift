import Foundation
import Testing
@testable import DirectorDomain

private func person(_ x: Double, _ y: Double, size: Double = 100, q: Double = 0.6) -> SubjectObservation {
    SubjectObservation(anchor: Point2(x: x, y: y), size: size, head: nil, bodyBounds: nil, quality: q)
}

@Suite("Subject tracking")
struct SubjectTrackingTests {
    @Test("A single person is accepted even far from a stale prediction")
    func singlePerson() {
        let r = SubjectTracking.pick([person(900, 300)], predicted: Point2(x: 100, y: 100), expectedSize: 100, imageWidth: 1080)
        #expect(r.subject?.anchor.x == 900 && !r.ambiguous)
    }

    @Test("A far bystander is ignored when the subject is near the prediction")
    func bystanderGated() {
        let r = SubjectTracking.pick([person(520, 600), person(1000, 600)], predicted: Point2(x: 500, y: 600), expectedSize: 100, imageWidth: 1080)
        #expect(r.subject?.anchor.x == 520 && !r.ambiguous)
    }

    @Test("Equal distance is resolved by apparent size, true ties are ambiguous")
    func sizeTieBreak() {
        let predicted = Point2(x: 540, y: 600)
        let bySize = SubjectTracking.pick([person(440, 600, size: 60), person(640, 600, size: 100)], predicted: predicted, expectedSize: 100, imageWidth: 1080)
        #expect(bySize.subject?.anchor.x == 640)
        let tie = SubjectTracking.pick([person(440, 600), person(640, 600)], predicted: predicted, expectedSize: 100, imageWidth: 1080)
        #expect(tie.subject == nil && tie.ambiguous)
    }

    @Test("Duplicate observations of one person merge into the more confident one")
    func duplicates() {
        let merged = SubjectTracking.mergeDuplicates([person(500, 500, q: 0.4), person(520, 505, q: 0.7), person(900, 500)])
        #expect(merged.count == 2)
        #expect(merged.contains { $0.anchor.x == 520 })
    }
}
