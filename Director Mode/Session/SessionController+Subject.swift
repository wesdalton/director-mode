import SwiftUI
import UIKit

extension SessionController {
    // MARK: Incoming media (Subject)

    func beginIncoming(shotID: ShotID, media: MediaDescriptor) async {
        // Only descriptors the authority recorded for a shot are accepted (kept shots once ended).
        guard localRole == .subject, state.expectedMedia(shotID: shotID, media: media) else { return }
        do {
            // One actor call, so the transfer is set up before any chunk that follows the manifest.
            let started = try await vault.beginIncoming(media, session: state.sessionID)
            if !started {
                // Already durable here (e.g. a resend after a lost receipt): confirm again.
                if media.kind == .original { availableOriginals.insert(media.assetID) }
                link.send(.durableReceipt(assetID: media.assetID, sha256: media.sha256))
            }
        } catch {
            // Bounded rejection: oversized or invalid declarations are never allocated.
        }
    }

    func receiveChunk(_ asset: AssetID, offset: UInt64, data: Data) async {
        do {
            guard let (descriptor, _) = try await vault.appendIncoming(asset, offset: offset, data: data) else { return }
            if descriptor.kind == .review, let shot = state.shots.first(where: { $0.review.assetID == descriptor.assetID }) {
                if let image = await vault.image(descriptor, session: state.sessionID, maxPixel: 1440) { reviewImages[shot.id] = image }
                pruneReviewImages()
            }
            // The shot was dropped while this finished (e.g. the session ended): keep nothing it doesn't need.
            guard state.expectedMedia(shotID: state.shots.first { $0.original == descriptor || $0.review == descriptor }?.id ?? ShotID(),
                                      media: descriptor) else {
                await vault.deleteAsset(descriptor, session: state.sessionID)
                return
            }
            if descriptor.kind == .original { availableOriginals.insert(descriptor.assetID) }
            // Durable receipt only after hash verification and atomic commit.
            link.send(.durableReceipt(assetID: descriptor.assetID, sha256: descriptor.sha256))
            resumeAwaitingExports()
        } catch VaultError.diskFull {
            await vault.cancelIncoming(asset)
            show(Toast(icon: .alert, message: "Not enough space to keep this photo.", duration: nil))
            link.send(.mediaNack(assetID: asset))
        } catch VaultError.unknownAsset {
            // Chunks of a transfer this phone declined or already finished; nothing to do.
        } catch {
            await vault.cancelIncoming(asset)
            link.send(.mediaNack(assetID: asset))
        }
    }

    /// Marks which originals are on this phone; full-size review images are only kept for the shots on screen.
    func loadLocalAvailability() async {
        for shot in state.shots where await vault.exists(shot.original, session: state.sessionID) {
            availableOriginals.insert(shot.original.assetID)
        }
        for shot in [state.currentShot, state.keptShots.last].compactMap({ $0 }) where reviewImages[shot.id] == nil {
            if let image = await vault.image(shot.review, session: state.sessionID, maxPixel: 1440) { reviewImages[shot.id] = image }
        }
    }

    /// Keep only the current shot and the latest kept shot in memory (~6 MB each); galleries load thumbnails.
    func pruneReviewImages() {
        let needed = Set([state.currentShot?.id, state.keptShots.last?.id].compactMap { $0 })
        for id in reviewImages.keys where !needed.contains(id) { reviewImages.removeValue(forKey: id) }
    }

    func reviewImage(for shot: ShotRecord) -> UIImage? { reviewImages[shot.id] }

    var lastKeptImage: UIImage? {
        state.keptShots.last.flatMap { reviewImages[$0.id] }
    }

    // MARK: Framing draft (§7.6)

    func makeDraft(for shot: ShotRecord) {
        let size = ImageSize(width: Double(shot.review.pixelWidth), height: Double(shot.review.pixelHeight))
        draft = FrameDraft(shotID: shot.id, size: size, reference: shot.referenceObservation, frame: .identity(for: size))
        let detector = personDetector
        let session = state.sessionID
        let review = shot.review
        Task {
            guard let data = await vault.data(review, session: session) else {
                if draft?.shotID == shot.id { draft?.detectionFinished = true }
                return
            }
            let poses = await detector(data)
            guard draft?.shotID == shot.id else { return }
            let candidates = poses.enumerated().map { PersonCandidate(id: $0.offset, observation: $0.element.observation(in: size)) }
                .filter { $0.observation.quality >= AutoFrame.minimumQuality }
            draft?.candidates = candidates
            draft?.detectionFinished = true
            if candidates.count == 1 {
                // Use the visible candidate unless it is the same person the Photographer measured.
                let only = candidates[0].observation
                if let pick = draft?.reference, (pick.anchor - only.anchor).length <= 0.05 * size.width {
                    draft?.reference = pick
                } else {
                    draft?.reference = only
                }
            }
            if candidates.count > 1, let photographerPick = shot.referenceObservation {
                // Default to the person the Photographer measured, but let the Subject tap another.
                draft?.reference = candidates.min { ($0.observation.anchor - photographerPick.anchor).length < ($1.observation.anchor - photographerPick.anchor).length }?.observation
            }
        }
    }

    func updateDraftFrame(_ frame: FrameTransform) {
        guard var d = draft else { return }
        d.frame = FrameGeometry.clamped(frame, in: d.size)
        d.message = nil
        draft = d
    }

    func removeDirection(_ dimension: CueDimension) {
        guard var d = draft else { return }
        switch d.plan.removing(dimension) {
        case .success(let frame):
            d.frame = frame
            d.message = nil
        case .failure(.outOfBounds):
            d.message = "Adjust the frame before removing this direction."
        case .failure(.notRequested):
            break
        }
        draft = d
        AccessibilityNotification.Announcement(d.message ?? "Removed. \(d.plan.chips.count) directions left").post()
    }

    func autoFrame(selecting candidate: Int? = nil) {
        guard var d = draft else { return }
        // An explicitly chosen reference person counts as the selection.
        let candidate = candidate ?? d.candidates.first(where: { $0.observation == d.reference && d.candidates.count > 1 })?.id
        switch AutoFrame.suggest(candidates: d.candidates, selected: candidate, size: d.size) {
        case .frame(let frame):
            if let candidate, let pick = d.candidates.first(where: { $0.id == candidate }) { d.reference = pick.observation }
            else if d.candidates.count == 1 { d.reference = d.candidates[0].observation }
            d.frame = frame
            d.selectingCandidate = false
            d.message = nil
        case .chooseCandidate:
            d.selectingCandidate = true
            d.message = "Tap the person to frame"
        case .noPerson:
            d.message = "Couldn't find a person. Adjust the frame yourself."
        }
        draft = d
    }

    func selectReference(_ candidate: PersonCandidate) {
        guard var d = draft else { return }
        let wasChoosingForAutoFrame = d.selectingCandidate
        d.reference = candidate.observation
        d.selectingCandidate = false
        d.message = nil
        draft = d
        if wasChoosingForAutoFrame { autoFrame(selecting: candidate.id) }
    }

    var sendDisabledReason: String? {
        guard let d = draft else { return "No shot to frame" }
        if pending != nil { return "Sending…" }
        if !linkAvailable && !isDemo { return "Reconnecting to \(partner.name)…" }
        if !d.plan.hasMeaningfulChange { return "Change the frame to send directions" }
        if !FrameGeometry.isWithinBounds(d.frame, in: d.size) { return "Adjust the frame to fit" }
        guard let reference = d.reference else {
            return d.detectionFinished ? "Couldn't find a person to guide. Shoot again with no changes." : "Finding the person in this shot…"
        }
        guard reference.size > 0, reference.quality >= AutoFrame.minimumQuality else {
            return "The person in this shot is too hard to measure. Shoot again with no changes."
        }
        // An unmeasured tilt can't anchor a Rotate request (§13.3: no reliable roll means θ = 0).
        if d.plan.requestsRotate, state.currentShot?.referenceRoll == nil {
            return "This shot's tilt wasn't measured. Remove Rotate or shoot again."
        }
        switch d.plan.reachability {
        case .ok: return nil
        case .finalOutside: return "Keep the person inside the new frame"
        case .aimTargetOutside: return "Rotate less or move the frame toward the person"
        case .lostWhileApproaching: return "Move the frame toward the person so they stay in view"
        }
    }

    func sendInstruction() {
        guard sendDisabledReason == nil, let d = draft, let reference = d.reference, let shot = state.currentShot, shot.id == d.shotID else { return }
        let instruction = d.plan.makeInstruction(id: InstructionID(), revision: state.latestInstructionRevision + 1, shot: shot,
                                                 observation: reference, referenceRoll: shot.referenceRoll ?? 0)
        // (Rotate is never requested when referenceRoll is nil; see sendDisabledReason.)
        submit(.sendInstruction(instruction))
    }

    /// Fresh, confident and preview-current match as seen on the Subject (§14.4).
    var subjectSeesMatch: Bool {
        guard let g = guidance, g.allMatched else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        return now - guidanceReceivedUptime <= 0.5 && previewRenderer.age <= 0.5
    }

    func dismissTeaching() {
        showTeaching = false
        profile.teachingSeenVersion = ProfileStore.onboardingVersion
    }

    func sendProfileName(_ name: String) {
        link.send(.profileUpdate(name: name))
    }
}
