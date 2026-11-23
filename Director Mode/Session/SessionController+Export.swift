import SwiftUI
import UIKit

extension SessionController {
    // MARK: Photos export with per-device receipts (§15)

    var effectiveDestination: SaveDestination {
        profile.saveDestination == .bothPhones && !(link is OfflineLink) ? .bothPhones : .thisPhone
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
            await retryExport(existing.request.batchID)
            return
        }

        let request = ExportRequest(batchID: BatchID(), sessionID: state.sessionID, items: items, destinations: destinations,
                                    initiator: localPeer, createdAt: Date())
        var batch = ExportBatch(request: request)
        if destinations.contains(partner.peerID) {
            if linkAvailable {
                link.send(.exportRequest(request))
            } else {
                batch.setAll(.pendingConsent, device: partner.peerID)
            }
        }
        exports.append(batch)
        persistExports()
        await performLocalSave(request.batchID)
    }

    func performLocalSave(_ batchID: BatchID) async {
        guard let index = exports.firstIndex(where: { $0.request.batchID == batchID }) else { return }
        let request = exports[index].request
        if !(await PhotoLibraryWriter.authorize()) {
            for item in request.items { setLocalExport(.failed, batchID: batchID, item: item) }
            show(Toast(icon: .alert, message: "Photos access is off for Director.", action: .openSettings, duration: nil))
            reportExportSummary(batchID)
            return
        }
        for item in request.items {
            guard let shot = state.shot(item.shotID) else { continue }
            let state = exports.first { $0.request.batchID == batchID }?.states[localPeer]?[item.assetID]
            if state == .saved { continue }
            guard await vault.exists(shot.original, session: self.state.sessionID) else {
                setLocalExport(.awaitingAsset, batchID: batchID, item: item)
                continue
            }
            // Persist the writing intent before calling PhotoKit so a crash surfaces as "uncertain" (§15.2).
            setLocalExport(.writing, batchID: batchID, item: item)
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
        let includesPartner = batch.request.destinations.contains(partner.peerID)
        let summary = batch.summary(local: localPeer, partner: includesPartner ? partner.peerID : nil, partnerName: partnerName)
        let action: ToastAction? = summary.needsAction ? .retryExport(batchID) : nil
        show(Toast(icon: summary.isComplete ? .circleCheck : (summary.needsAction ? .alert : .loader), message: summary.text,
                   action: action, duration: summary.isComplete ? 3 : nil))
    }

    func applyExportReceipt(_ receipt: ExportReceipt) {
        guard let index = exports.firstIndex(where: { $0.request.batchID == receipt.batchID }) else { return }
        exports[index].apply(receipt)
        persistExports()
        if exports[index].request.initiator == localPeer { reportExportSummary(receipt.batchID) }
    }

    /// Remote consent: "Save N photos from this session to Photos?" (§15.1)
    func respondToIncomingExport(accept: Bool) async {
        guard let request = incomingExport else { return }
        incomingExport = nil
        var batch = ExportBatch(request: request)
        if !accept {
            batch.setAll(.declined, device: localPeer)
            exports.append(batch)
            persistExports()
            for item in request.items {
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
        // Retry only unresolved local destinations; the partner retries its own on request.
        for item in exports[index].unresolvedAssets(for: localPeer) {
            if exports[index].states[localPeer]?[item.assetID] == .uncertain || exports[index].states[localPeer]?[item.assetID] == .failed {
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

    func persistExports() {
        guard let repository else { return }
        let batches = exports, session = state.sessionID
        Task { try? await repository.saveExports(batches, session: session) }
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
