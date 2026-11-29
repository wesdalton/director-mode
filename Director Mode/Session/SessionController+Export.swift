import SwiftUI
import UIKit

extension SessionController {
    // MARK: Photos export with per-device receipts (§15)

    var effectiveDestination: SaveDestination {
        profile.saveDestination == .bothPhones && !(link is OfflineLink) && !partnerLeft ? .bothPhones : .thisPhone
    }

    func saveTitle(forCount count: Int) -> String {
        effectiveDestination == .bothPhones ? "Save to both phones" : "Save to this phone"
    }

    var latestExportSummary: ExportBatch.Summary? {
        guard let batch = exports.last else { return nil }
        return batch.summary(local: localPeer, partner: batch.request.destinations.contains(partner.peerID) ? partner.peerID : nil, partnerName: partnerName)
    }

    /// Start an export of the given kept shots. Repeated taps for an already-saved selection do not write again.
    func startExport(_ shots: [ShotRecord]) async {
        let keptIDs = Set(state.keptShots.map(\.id))
        let kept = shots.filter { keptIDs.contains($0.id) }
        guard !kept.isEmpty else { return }
        let items = kept.map { ExportItem(shotID: $0.id, assetID: $0.original.assetID, sha256: $0.original.sha256) }
        var destinations = [localPeer]
        if effectiveDestination == .bothPhones { destinations.append(partner.peerID) }

        if let existing = exports.first(where: { Set($0.request.items) == Set(items) && Set($0.request.destinations) == Set(destinations) }) {
            let summary = existing.summary(local: localPeer, partner: destinations.count > 1 ? partner.peerID : nil, partnerName: partnerName)
            if summary.isComplete { show(Toast(icon: .circleCheck, message: summary.text)); return }
            // A possibly-completed save is only repeated through its explicit Retry (§15.2).
            if existing.states[localPeer]?.values.contains(.uncertain) == true {
                reportExportSummary(existing.request.batchID)
                return
            }
            await retryExport(existing.request.batchID)
            return
        }

        let request = ExportRequest(batchID: BatchID(), sessionID: state.sessionID, items: items, destinations: destinations,
                                    initiator: localPeer, createdAt: Date())
        let batch = ExportBatch(request: request)
        if destinations.contains(partner.peerID) {
            // Offline: stays pending and is re-sent after reconnecting (resendPendingExportRequests).
            if linkAvailable { link.send(.exportRequest(request)) }
        }
        exports.append(batch)
        await persistExportsNow()
        await performLocalSave(request.batchID)
    }

    func performLocalSave(_ batchID: BatchID) async {
        // One writer per batch: overlapping runs would write the same original twice.
        guard savingBatches.insert(batchID).inserted else { return }
        defer { savingBatches.remove(batchID) }
        guard let index = exports.firstIndex(where: { $0.request.batchID == batchID }) else { return }
        let request = exports[index].request
        if !(await PhotoLibraryWriter.authorize()) {
            for item in request.items { setLocalExport(.failed, batchID: batchID, item: item) }
            show(Toast(icon: .alert, message: "Photos access is off for Director. Turn it on in Settings to save.", action: .openSettings, duration: nil))
            return
        }
        for item in request.items {
            guard let shot = state.shot(item.shotID) else { continue }
            let state = exports.first { $0.request.batchID == batchID }?.states[localPeer]?[item.assetID]
            if state == .saved || state == .writing { continue }
            // The same photo may already be in Photos from another save (all kept vs. this photo).
            switch localStateElsewhere(item, excluding: batchID) {
            case .saved?:
                setLocalExport(.saved, batchID: batchID, item: item)
                continue
            case .uncertain?, .writing?:
                setLocalExport(.uncertain, batchID: batchID, item: item)
                continue
            default:
                break
            }
            guard await vault.exists(shot.original, session: self.state.sessionID) else {
                setLocalExport(.awaitingAsset, batchID: batchID, item: item)
                continue
            }
            // Persist the writing intent before calling PhotoKit so a crash surfaces as "uncertain" (§15.2).
            setLocalExport(.writing, batchID: batchID, item: item)
            await persistExportsNow()
            let url = await vault.finalURL(shot.original, session: self.state.sessionID)
            do {
                _ = try await PhotoLibraryWriter.save(fileURL: url)
                setLocalExport(.saved, batchID: batchID, item: item)
            } catch {
                setLocalExport(.failed, batchID: batchID, item: item)
            }
        }
        reportExportSummary(batchID)
    }

    /// This phone's result for the same original in any other batch.
    func localStateElsewhere(_ item: ExportItem, excluding batchID: BatchID) -> AssetExportState? {
        let states = exports.filter { $0.request.batchID != batchID && $0.request.items.contains(item) }
            .compactMap { $0.states[localPeer]?[item.assetID] }
        if states.contains(.saved) { return .saved }
        if states.contains(.uncertain) { return .uncertain }
        if states.contains(.writing) { return .writing }
        return nil
    }

    private func setLocalExport(_ assetState: AssetExportState, batchID: BatchID, item: ExportItem) {
        guard let index = exports.firstIndex(where: { $0.request.batchID == batchID }) else { return }
        exports[index].set(assetState, device: localPeer, asset: item.assetID)
        persistExports()
        if assetState == .saved || assetState == .failed || assetState == .declined {
            link.send(.exportReceipt(ExportReceipt(batchID: batchID, device: localPeer, assetID: item.assetID,
                                                   sha256: item.sha256, state: assetState, completedAt: Date())))
        }
    }

    private func reportExportSummary(_ batchID: BatchID) {
        guard let batch = exports.first(where: { $0.request.batchID == batchID }) else { return }
        // Only the initiator reports both phones; the partner reports its own save.
        let includesPartner = batch.request.initiator == localPeer && batch.request.destinations.contains(partner.peerID)
        let summary = batch.summary(local: localPeer, partner: includesPartner ? partner.peerID : nil, partnerName: partnerName)
        let localFailed = batch.states[localPeer]?.values.contains(.failed) == true
        let action: ToastAction? = !summary.needsAction ? nil : (localFailed && PhotoLibraryWriter.isDenied ? .openSettings : .retryExport(batchID))
        show(Toast(icon: summary.isComplete ? .circleCheck : (summary.needsAction ? .alert : .loader), message: summary.text,
                   action: action, duration: summary.isComplete ? 3 : nil))
    }

    func applyExportReceipt(_ receipt: ExportReceipt) {
        guard let index = exports.firstIndex(where: { $0.request.batchID == receipt.batchID }) else {
            // The consent alert may still be open; keep the receipt for when the batch exists.
            guard pendingReceipts.count < 8 || pendingReceipts[receipt.batchID] != nil,
                  (pendingReceipts[receipt.batchID]?.count ?? 0) < 256 else { return }
            pendingReceipts[receipt.batchID, default: []].append(receipt)
            return
        }
        exports[index].apply(receipt)
        persistExports()
        if exports[index].request.initiator == localPeer { reportExportSummary(receipt.batchID) }
    }

    /// Remote consent: "Save N photos from this session to Photos?" (§15.1)
    func respondToIncomingExport(accept: Bool) async {
        guard let request = incomingExport else { return }
        incomingExport = nil
        await respond(to: request, accept: accept)
    }

    func respond(to request: ExportRequest, accept: Bool) async {
        var batch = exports.first(where: { $0.request.batchID == request.batchID }) ?? ExportBatch(request: request)
        for receipt in pendingReceipts.removeValue(forKey: request.batchID) ?? [] { batch.apply(receipt) }
        exports.removeAll { $0.request.batchID == request.batchID }
        if accept {
            // Retry only what this phone hasn't saved.
            for item in batch.unresolvedAssets(for: localPeer) { batch.states[localPeer]?[item.assetID] = .pendingConsent }
        }
        if !accept {
            batch.setAll(.declined, device: localPeer)
            exports.append(batch)
            persistExports()
            for item in request.items where batch.states[localPeer]?[item.assetID] != .saved {
                link.send(.exportReceipt(ExportReceipt(batchID: request.batchID, device: localPeer, assetID: item.assetID,
                                                       sha256: item.sha256, state: .declined, completedAt: Date())))
            }
            return
        }
        exports.append(batch)
        persistExports()
        await performLocalSave(request.batchID)
    }

    func retryExport(_ batchID: BatchID) async {
        guard let index = exports.firstIndex(where: { $0.request.batchID == batchID }) else { return }
        // Retry only unresolved local destinations; the partner retries its own on request. An explicit
        // Retry of a possibly-completed save clears that state everywhere so it is written once more.
        for item in exports[index].unresolvedAssets(for: localPeer) {
            let s = exports[index].states[localPeer]?[item.assetID]
            if s == .uncertain || s == .failed {
                for j in exports.indices where exports[j].states[localPeer]?[item.assetID] == .uncertain {
                    exports[j].states[localPeer]?[item.assetID] = .failed
                }
                exports[index].states[localPeer]?[item.assetID] = .pendingConsent
            }
        }
        if exports[index].request.destinations.contains(partner.peerID), exports[index].outcome(partner.peerID) != .saved, linkAvailable {
            link.send(.exportRequest(exports[index].request))
        }
        await performLocalSave(batchID)
    }

    func resumeAwaitingExports() {
        for batch in exports where batch.states[localPeer]?.values.contains(.awaitingAsset) == true {
            Task { await performLocalSave(batch.request.batchID) }
        }
    }

    /// Export saves are chained so an older snapshot can never land after a newer one.
    func persistExports() { _ = enqueueExportSave() }

    @discardableResult
    func enqueueExportSave() -> Task<Void, Never>? {
        guard let repository else { return nil }
        let batches = exports, session = state.sessionID, previous = exportSaveTask
        let task = Task {
            await previous?.value
            try? await repository.saveExports(batches, session: session)
        }
        exportSaveTask = task
        return task
    }

    /// Awaited save, used before PhotoKit writes so a crash can be reported as "may have completed".
    func persistExportsNow() async {
        await enqueueExportSave()?.value
    }

    /// The partner can no longer answer (left, or this is History): its pending saves become unavailable.
    func markPartnerExportsUnavailable() {
        var changed = false
        for i in exports.indices where exports[i].request.destinations.contains(partner.peerID) {
            for (asset, value) in exports[i].states[partner.peerID] ?? [:] where value.isPending {
                exports[i].states[partner.peerID]?[asset] = .unavailable
                changed = true
            }
        }
        if changed { persistExports() }
    }

    /// After reconnecting, re-ask the partner for any of our batches it never answered.
    func resendPendingExportRequests() {
        guard linkAvailable else { return }
        for i in exports.indices where exports[i].request.initiator == localPeer && exports[i].request.destinations.contains(partner.peerID) {
            let states = exports[i].states[partner.peerID]?.values.map { $0 } ?? []
            guard states.contains(.unavailable) || states.contains(.pendingConsent) else { continue }
            for item in exports[i].request.items where exports[i].states[partner.peerID]?[item.assetID] == .unavailable {
                exports[i].states[partner.peerID]?[item.assetID] = .pendingConsent
            }
            link.send(.exportRequest(exports[i].request))
        }
        persistExports()
    }

    // MARK: Share

    func shareURLs(for shots: [ShotRecord]) async -> [URL]? {
        var items: [(MediaDescriptor, SessionID, String)] = []
        for shot in shots {
            guard await vault.exists(shot.original, session: state.sessionID) else { return nil }
            items.append((shot.original, state.sessionID, "Director-Shot-\(shot.number)"))
        }
        return try? await vault.shareCopies(items)
    }
}
