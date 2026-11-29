import Foundation

/// User-facing status copy derived from committed state, so both phones say the same thing.
enum SessionCopy {
    static func photographerStatus(_ state: SessionState, captureInFlight: Bool) -> String? {
        let subject = state.subject.name
        if captureInFlight { return "Taking photo…" }
        switch state.phase {
        case .deliveringReview, .awaitingDecision:
            guard let shot = state.currentShot else { return nil }
            return "Shot \(shot.number) sent · waiting for \(subject)"
        case .editingNextFrame:
            guard let shot = state.currentShot else { return nil }
            switch shot.decision {
            case .deleted: return "\(subject) deleted Shot \(shot.number) · framing the next shot"
            case .kept: return "\(subject) kept Shot \(shot.number) · framing the next shot"
            case .unreviewed: return "Shot \(shot.number) sent · waiting for \(subject)"
            }
        default:
            return nil
        }
    }

    static func shutterDisabledReason(_ state: SessionState, captureInFlight: Bool) -> String? {
        if state.lifecycle == .ended { return "Session ended" }
        if captureInFlight { return "Taking photo…" }
        switch state.phase {
        case .deliveringReview, .awaitingDecision, .editingNextFrame, .capturing:
            return "Waiting for \(state.subject.name)"
        default:
            return nil
        }
    }

    static func zoomDisabledReason(_ state: SessionState) -> String? {
        switch state.phase {
        case .ready: return nil
        case .guiding: return "Take a photo, then choose no changes to adjust zoom."
        default: return "Waiting for \(state.subject.name)"
        }
    }

    static func endWarnings(_ state: SessionState, captureInFlight: Bool) -> [String] {
        var lines: [String] = []
        let n = state.unreviewedCount
        if n == 1 { lines.append("1 unreviewed photo won't be kept.") }
        if n > 1 { lines.append("\(n) unreviewed photos won't be kept.") }
        if captureInFlight { lines.append("The photo being taken has not been reviewed and won't be kept.") }
        return lines
    }

    static func keptSummary(kept: Int, captured: Int) -> String { "\(kept) kept of \(captured)" }

    static func initials(for name: String) -> String {
        let parts = name.split(whereSeparator: { $0.isWhitespace }).prefix(2)
        let letters = parts.compactMap { $0.first.map { String($0) } }
        let joined = letters.joined().uppercased()
        return joined.isEmpty ? "?" : joined
    }

    /// Profile names are 1–40 grapheme clusters after trimming. Control and format characters
    /// (including bidirectional overrides) are removed so a remote name can't spoof the UI.
    static func validatedName(_ raw: String) -> String? {
        guard raw.utf8.count <= 1024 else { return nil }
        let cleaned = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
            $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
        }))
        let collapsed = cleaned.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !collapsed.isEmpty, collapsed.count <= 40 else { return nil }
        return collapsed
    }
}
