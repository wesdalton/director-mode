import Foundation

/// Live subject selection for guidance (§14.2 step 2). Pure so it can be unit-tested.
enum SubjectTracking {
    /// Vision can return two observations for one person; keep the more confident one.
    static func mergeDuplicates(_ people: [SubjectObservation]) -> [SubjectObservation] {
        var result: [SubjectObservation] = []
        for person in people.sorted(by: { $0.quality > $1.quality }) {
            let duplicate = result.contains { ($0.anchor - person.anchor).length < 0.5 * max($0.size, person.size) }
            if !duplicate { result.append(person) }
        }
        return result
    }

    /// One person is always accepted (the Photographer may have moved since the reference). With several,
    /// prefer people near the prediction and close to the expected apparent size; near-ties are ambiguous.
    static func pick(_ people: [SubjectObservation], predicted: Point2, expectedSize: Double,
                     imageWidth: Double) -> (subject: SubjectObservation?, ambiguous: Bool) {
        guard people.count > 1 else { return (people.first, false) }
        let gate = 0.3 * imageWidth
        let near = people.filter { ($0.anchor - predicted).length <= gate }
        let pool = near.isEmpty ? people : near
        guard pool.count > 1 else { return (pool.first, false) }
        func score(_ o: SubjectObservation) -> Double {
            let distance = (o.anchor - predicted).length / imageWidth
            let sizeError = expectedSize > 0 && o.size > 0 ? abs(log(o.size / expectedSize)) : 1
            return distance + 0.5 * sizeError
        }
        let ranked = pool.sorted { score($0) < score($1) }
        if score(ranked[1]) - score(ranked[0]) < 0.03 { return (nil, true) }
        return (ranked[0], false)
    }
}
