import Foundation

enum AssetExportState: String, Codable, Sendable, Equatable {
    case pendingConsent, awaitingAsset, writing, saved, declined, failed, uncertain, unavailable

    var isTerminalSuccess: Bool { self == .saved }
    var isPending: Bool { self == .pendingConsent || self == .awaitingAsset || self == .writing }
}

struct ExportRequest: Codable, Sendable, Equatable {
    var batchID: BatchID
    var sessionID: SessionID
    /// Frozen, ordered kept-shot selection with original hashes.
    var items: [ExportItem]
    var destinations: [PeerID]
    var initiator: PeerID
    var createdAt: Date
}

struct ExportItem: Codable, Sendable, Equatable, Hashable {
    var shotID: ShotID
    var assetID: AssetID
    var sha256: String
}

struct ExportReceipt: Codable, Sendable, Equatable {
    var batchID: BatchID
    var device: PeerID
    var assetID: AssetID
    var sha256: String
    var state: AssetExportState
    var completedAt: Date
}

/// Per-device, per-asset export truth (§15.2). Success copy only comes from receipts.
struct ExportBatch: Codable, Sendable, Equatable {
    var request: ExportRequest
    var states: [PeerID: [AssetID: AssetExportState]]

    init(request: ExportRequest) {
        self.request = request
        var s: [PeerID: [AssetID: AssetExportState]] = [:]
        for device in request.destinations {
            // A malformed remote request listing an asset twice must not trap.
            s[device] = Dictionary(request.items.map { ($0.assetID, AssetExportState.pendingConsent) }, uniquingKeysWith: { a, _ in a })
        }
        states = s
    }

    mutating func set(_ state: AssetExportState, device: PeerID, asset: AssetID) {
        guard states[device]?[asset] != nil else { return }
        // A recorded success is never downgraded by a late duplicate.
        if states[device]?[asset] == .saved && state != .saved { return }
        states[device]?[asset] = state
    }

    mutating func setAll(_ state: AssetExportState, device: PeerID) {
        for item in request.items { set(state, device: device, asset: item.assetID) }
    }

    mutating func apply(_ receipt: ExportReceipt) {
        guard receipt.batchID == request.batchID,
              request.items.contains(where: { $0.assetID == receipt.assetID && $0.sha256 == receipt.sha256 }) else { return }
        set(receipt.state, device: receipt.device, asset: receipt.assetID)
    }

    func savedCount(_ device: PeerID) -> Int { states[device]?.values.filter { $0 == .saved }.count ?? 0 }
    var total: Int { request.items.count }

    enum DeviceOutcome: Equatable { case saved, partial(Int), pending, declined, failed, uncertain, unavailable, notRequested }

    func outcome(_ device: PeerID) -> DeviceOutcome {
        guard let values = states[device]?.values else { return .notRequested }
        let list = Array(values)
        if list.allSatisfy({ $0 == .saved }) { return .saved }
        if list.contains(.uncertain) { return .uncertain }
        if list.contains(where: { $0.isPending }) { return .pending }
        let saved = list.filter { $0 == .saved }.count
        if saved > 0 { return .partial(saved) }
        if list.contains(.failed) { return .failed }
        if list.contains(.declined) { return .declined }
        return .unavailable
    }

    func unresolvedAssets(for device: PeerID) -> [ExportItem] {
        request.items.filter { states[device]?[$0.assetID] != .saved }
    }

    struct Summary: Equatable {
        var text: String
        var isComplete: Bool
        var isInProgress: Bool
        var needsAction: Bool
    }

    func summary(local: PeerID, partner: PeerID?, partnerName: String) -> Summary {
        let localOutcome = outcome(local)
        let remoteOutcome = partner.map { outcome($0) } ?? .notRequested
        let bothRequested = remoteOutcome != .notRequested

        if localOutcome == .uncertain {
            return Summary(text: "This save may have completed. Retrying could create a duplicate.", isComplete: false, isInProgress: false, needsAction: true)
        }
        if !bothRequested {
            switch localOutcome {
            case .saved: return Summary(text: "Saved to this phone", isComplete: true, isInProgress: false, needsAction: false)
            case .pending: return Summary(text: "Saving…", isComplete: false, isInProgress: true, needsAction: false)
            case .partial(let n): return Summary(text: "Saved \(n) of \(total) here", isComplete: false, isInProgress: false, needsAction: true)
            default: return Summary(text: "Couldn't save to this phone", isComplete: false, isInProgress: false, needsAction: true)
            }
        }

        func make(_ text: String, complete: Bool = false, progress: Bool = false, action: Bool = false) -> Summary {
            Summary(text: text, isComplete: complete, isInProgress: progress, needsAction: action)
        }
        if localOutcome == .saved {
            switch remoteOutcome {
            case .saved: return make("Saved to both phones", complete: true)
            case .pending: return make("Saved here · waiting for \(partnerName)", progress: true)
            case .declined: return make("Saved here · \(partnerName) hasn't saved yet")
            case .unavailable: return make("Saved here · \(partnerName)'s phone isn't reachable", action: true)
            case .partial(let n): return make("Saved here · \(n) of \(total) saved on \(partnerName)'s phone", action: true)
            default: return make("Saved here · couldn't save on \(partnerName)'s phone", action: true)
            }
        }
        if remoteOutcome == .saved {
            if localOutcome == .pending { return make("Saving…", progress: true) }
            return make("Saved on \(partnerName)'s phone · couldn't save here", action: true)
        }
        if localOutcome == .pending || remoteOutcome == .pending { return make("Saving…", progress: true) }
        if case .partial(let n) = localOutcome { return make("Saved \(n) of \(total) here", action: true) }
        if localOutcome == .declined && remoteOutcome == .declined { return make("Not saved") }
        return make("Couldn't save on either phone", action: true)
    }
}
