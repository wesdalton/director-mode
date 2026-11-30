import SwiftUI
import UIKit

extension SessionController {
    // MARK: Camera

    func startCamera() async {
        guard let camera else { return }
        cameraError = nil
        do {
            try await camera.start(
                previewSink: link.previewSink,
                poseSink: { [weak self] sample in Task { @MainActor in self?.handlePose(sample) } },
                interruption: { [weak self] interrupted in Task { @MainActor in self?.cameraInterrupted = interrupted } }
            )
            // The session may have ended or gone to the background while the camera was starting.
            guard isActive, foreground, !isClosed else { camera.stop(); return }
            cameraInterrupted = false
            capabilities = camera.capabilities
            // Keep the zoomed configuration's ID across a restart; only the 1× configuration has the cached ID.
            if !zoomTwoX, let id = camera.capabilities?.configurationID { cameraConfigurationID = id }
            if zoomTwoX { _ = await camera.setZoom(twoX: true) }
            updatePreviewStreaming()
            camera.setPoseSampling(state.activeInstruction != nil)
        } catch is CancellationError {
            return
        } catch let error as CameraError {
            cameraError = error
        } catch {
            cameraError = .unavailable
        }
    }

    var shutterDisabledReason: String? {
        if cameraError != nil { return "Camera unavailable" }
        if zoomInFlight { return "Zooming…" }
        if cameraInterrupted { return "Camera paused" }
        if !linkAvailable && !isDemo { return "Reconnecting to \(partnerName)…" }
        return SessionCopy.shutterDisabledReason(state, captureInFlight: captureInFlight)
    }

    var canCapture: Bool {
        guard localRole == .photographer, shutterDisabledReason == nil, let authority else { return false }
        if case .success = authority.captureAvailability { return true }
        return false
    }

    var zoomDisabledReason: String? {
        if capabilities?.supportsTwoX != true { return "2× isn't available on this camera" }
        if captureInFlight { return "Taking photo…" }
        if zoomInFlight { return "Zooming…" }
        return SessionCopy.zoomDisabledReason(state)
    }

    var flashDisabledReason: String? {
        capabilities?.hasFlash == true ? nil : "This camera has no flash"
    }

    func toggleFlash() {
        if let reason = flashDisabledReason {
            show(Toast(icon: .info, message: reason))
            return
        }
        flashOn.toggle()
    }

    func toggleZoom() {
        guard zoomDisabledReason == nil, let camera else { return }
        let target = !zoomTwoX
        zoomInFlight = true
        Task {
            defer { zoomInFlight = false }
            if await camera.setZoom(twoX: target) {
                zoomTwoX = target
                // A zoom change is a new camera configuration; later references record it.
                cameraConfigurationID = CameraConfigurationID()
            }
        }
    }

    func focus(at devicePoint: CGPoint) { camera?.focus(at: devicePoint) }

    // MARK: Capture transaction (§12.2)

    func capture() {
        guard canCapture, var authority, let camera else { return }
        guard authority.beginCapture() else { return }
        self.authority = authority
        onCaptureStarted?()
        captureInFlight = true
        let outcome: GuidanceOutcome = state.activeInstruction == nil ? .undirected : (guidance?.allMatched == true ? .matched : .capturedEarly)
        let instructionID = state.activeInstruction?.id
        let roll = camera.latestRoll?.roll
        let configuration = cameraConfigurationID
        let session = state.sessionID
        let flash = flashOn && capabilities?.hasFlash == true
        captureFlash = true
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            captureFlash = false
        }
        Task {
            do {
                let still = try await camera.capture(flash: flash)
                guard let (reviewData, rw, rh) = await Self.makeReview(still.data) else { throw CameraError.captureFailed }
                let people = await camera.detectPeople(inReview: reviewData, still: still)
                let original = try await vault.store(still.data, asset: AssetID(), kind: .original, uti: still.uti,
                                                     width: still.width, height: still.height, session: session)
                let review = try await vault.store(reviewData, asset: AssetID(), kind: .review, uti: "public.jpeg",
                                                   width: rw, height: rh, session: session)
                let reviewSize = ImageSize(width: Double(rw), height: Double(rh))
                let confident = people.filter { $0.quality >= AutoFrame.minimumQuality }
                let observation = (confident.isEmpty ? people : confident)
                    .max { $0.observation(in: reviewSize).size < $1.observation(in: reviewSize).size }?
                    .observation(in: reviewSize)
                availableOriginals.insert(original.assetID)
                let shot = ShotRecord(id: ShotID(), number: 0, capturedAt: now(), decision: .unreviewed, decisionRevision: 0,
                                      guidanceOutcome: outcome, instructionID: instructionID, cameraConfigurationID: configuration,
                                      original: original, review: review, referenceObservation: observation, referenceRoll: roll)
                guard var a = self.authority, let event = a.commitCapture(shot, now: now()) else {
                    // The session ended while capturing: the photo is excluded and its pixels are removed.
                    await vault.deleteAsset(original, session: session)
                    await vault.deleteAsset(review, session: session)
                    self.authority?.failCapture()
                    captureInFlight = false
                    return
                }
                self.authority = a
                captureInFlight = false
                // Broadcast in the same main-actor turn as the commit so no other event can slip in between.
                broadcast([event])
                guard case .shotCaptured(let committed) = event.event else { return }
                // Only the review image goes now; the full original follows once the Subject keeps the shot,
                // so the review arrives fast and deleted shots never cost a multi-megabyte transfer.
                enqueueSend(committed.id, committed.review)
                unacknowledged[committed.original.assetID] = (committed.id, committed.original)
                if let image = await vault.image(review, session: session, maxPixel: 1440) { reviewImages[committed.id] = image }
                pruneReviewImages()
            } catch let error as VaultError where error == .diskFull {
                self.authority?.failCapture()
                captureInFlight = false
                show(Toast(icon: .alert, message: "Not enough space to keep this photo.", duration: nil))
            } catch {
                self.authority?.failCapture()
                captureInFlight = false
                show(Toast(icon: .alert, message: "Couldn't take the photo. Try again."))
            }
        }
    }

    @concurrent
    nonisolated static func makeReview(_ data: Data) async -> (Data, Int, Int)? {
        ImageTools.reviewDerivative(from: data)
    }

    // MARK: Media transfer (Photographer → Subject)

    func enqueueSend(_ shotID: ShotID, _ descriptor: MediaDescriptor) {
        unacknowledged[descriptor.assetID] = (shotID, descriptor)
        let previous = mediaQueue
        let session = state.sessionID
        let generation = linkGeneration
        mediaQueue = Task { [weak self] in
            await previous?.value
            guard let self, self.unacknowledged[descriptor.assetID] != nil else { return }
            // Each asset is sent at most once per connection; a resume starts a new generation.
            guard self.sentGeneration[descriptor.assetID] != generation, generation == self.linkGeneration else { return }
            // Originals are only needed for kept shots (Keep after Undo sends it then).
            if descriptor.kind == .original, self.state.shot(shotID)?.decision != .kept { return }
            guard let data = await self.vault.data(descriptor, session: session) else { return }
            let start = Int(self.resumeOffsets.removeValue(forKey: descriptor.assetID) ?? 0)
            self.link.send(.mediaManifest(shotID: shotID, media: descriptor))
            if await self.link.sendResource(assetID: descriptor.assetID, data: data, from: start < data.count ? start : 0) {
                self.sentGeneration[descriptor.assetID] = generation
            }
        }
    }

    /// Review derivatives first (current shot first), then kept originals; other originals aren't sent.
    func resendUnacknowledged() {
        let current = state.currentShot?.id
        func rank(_ item: (ShotID, MediaDescriptor)) -> Int {
            if item.1.kind == .review { return item.0 == current ? 0 : 1 }
            return state.shot(item.0)?.decision == .deleted ? 4 : (state.shot(item.0)?.decision == .kept ? 2 : 3)
        }
        let ordered = unacknowledged.values.sorted { (rank($0), state.shot($0.0)?.number ?? 0) < (rank($1), state.shot($1.0)?.number ?? 0) }
        for item in ordered { enqueueSend(item.0, item.1) }
    }

    /// The Subject couldn't commit an asset: send it again (bounded, so a full disk doesn't loop forever).
    func handleNack(_ asset: AssetID) {
        guard localRole == .photographer, let (shotID, descriptor) = unacknowledged[asset] else { return }
        let count = (nackCounts[asset] ?? 0) + 1
        nackCounts[asset] = count
        guard count <= 3 else { return }
        sentGeneration[asset] = nil
        resumeOffsets[asset] = nil
        enqueueSend(shotID, descriptor)
    }

    /// Originals of shots kept after a delete (Undo then Keep) are sent again if they were skipped.
    func resendKeptOriginalsIfNeeded() {
        guard localRole == .photographer else { return }
        for shot in state.shots where shot.decision == .kept {
            if unacknowledged[shot.original.assetID] != nil, sentGeneration[shot.original.assetID] != linkGeneration {
                enqueueSend(shot.id, shot.original)
            }
        }
    }

    func handleReceipt(_ asset: AssetID, sha: String) {
        guard localRole == .photographer, let (shotID, descriptor) = unacknowledged[asset], descriptor.sha256 == sha else { return }
        unacknowledged.removeValue(forKey: asset)
        if descriptor.kind == .review, var authority, let event = authority.markReviewAvailable(shotID, now: Date()) {
            self.authority = authority
            broadcast([event])
        }
    }

    // MARK: Commands from the Subject

    func handleCommand(_ envelope: CommandEnvelope) {
        guard var authority else { return }
        let (outcome, events) = authority.handle(envelope.command, operationID: envelope.operationID, actor: .subject, now: Date())
        self.authority = authority
        broadcast(events)
        link.send(.commandResult(operationID: envelope.operationID, outcome: outcome))
    }

    // MARK: Guidance (§14)

    func instructionChanged() {
        trackedAnchor = nil
        sizeHistory = []
        lastMeasurement = nil
        guidanceState = GuidanceReducer.State()
        guidance = nil
        if let instruction = state.activeInstruction {
            guidanceReducer = GuidanceReducer(instruction: instruction)
            trackedAnchor = instruction.referenceObservation.anchor
            camera?.setPoseSampling(true)
            if localRole == .subject {
                show(Toast(icon: .circleCheck, message: "Sent to \(partnerName)"))
            }
        } else {
            guidanceReducer = nil
            camera?.setPoseSampling(false)
            if localRole == .photographer { link.send(.guidanceCleared) }
        }
    }

    func revokeGuidanceOnPhotographer() {
        guard localRole == .photographer, guidanceReducer != nil else { return }
        guidanceState = GuidanceReducer.State()
        trackedAnchor = state.activeInstruction?.referenceObservation.anchor
        sizeHistory = []
        if var g = guidance {
            g.allMatched = false
            g.reliable = false
            g.issue = .livePaused
            g.liveFrame = nil
            guidance = g
            link.send(.guidance(g))
        }
    }

    func handlePose(_ sample: PoseSample) {
        guard localRole == .photographer, let reducer = guidanceReducer, let instruction = state.activeInstruction,
              foreground, !partnerPaused, !activeGalleryPresented else { return }
        let size = instruction.imageSize
        let observations = SubjectTracking.mergeDuplicates(sample.persons.map { $0.observation(in: size) }.filter { $0.size > 0 })
        let (picked, ambiguous) = SubjectTracking.pick(observations, predicted: trackedAnchor ?? instruction.referenceObservation.anchor,
                                                   expectedSize: sizeHistory.last ?? instruction.referenceObservation.size,
                                                   imageWidth: size.width)
        var issue: GuidanceIssue? = ambiguous ? .multiplePeople : (picked == nil ? .findingSubject : nil)
        let chosen = picked

        var scaleObservable = false
        var magnification: Double?
        if let c = chosen {
            // A large jump means a different person or a re-acquisition: restart the size history.
            if let previous = trackedAnchor, (c.anchor - previous).length > 0.3 * size.width { sizeHistory = [] }
            trackedAnchor = c.anchor
            sizeHistory.append(c.size)
            if sizeHistory.count > 5 { sizeHistory.removeFirst() }
            let mean = sizeHistory.reduce(0, +) / Double(sizeHistory.count)
            let variance = sizeHistory.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(sizeHistory.count)
            let relativeSpread = mean > 0 ? variance.squareRoot() / mean : 1
            // Positive observability: detected shoulders with a stable apparent size over recent samples.
            scaleObservable = sizeHistory.count >= 3 && relativeSpread < 0.1
            magnification = instruction.referenceObservation.size > 0 ? c.size / instruction.referenceObservation.size : nil
            if !scaleObservable, instruction.dimensions.contains(.distance) { issue = issue ?? .holdSteady }
        } else if !ambiguous {
            sizeHistory = []
        }
        // Roll sampled on the video queue at frame time; fall back to the latest reading.
        let roll = sample.roll ?? camera?.latestRoll
        let measurement = GuidanceMeasurement(frameTime: sample.time, magnification: magnification, anchor: chosen?.anchor,
                                              subjectReliable: chosen != nil, scaleObservable: scaleObservable,
                                              roll: roll?.roll, rollTime: roll?.time, subjectIssue: issue)
        lastMeasurement = measurement
        let now = ProcessInfo.processInfo.systemUptime
        #if DEBUG
        poseDebug = "\(sample.persons.count) people · q \(String(format: "%.2f", chosen?.quality ?? 0)) · \(sample.imageWidth)×\(sample.imageHeight)"
            + " · age \(Int((now - sample.time) * 1000))ms"
            + (magnification.map { String(format: " · k %.2f", $0) } ?? "") + (scaleObservable ? "" : " · scale?")
        #endif
        let (s, snapshot) = reducer.reduce(guidanceState, measurement: measurement, now: now)
        guidanceState = s
        publishGuidance(snapshot, force: false)
    }


    func publishGuidance(_ snapshot: GuidanceSnapshot, force: Bool) {
        let previous = guidance
        guidance = snapshot
        announceGuidanceTransition(wasMatched: previous?.allMatched ?? false, previousCompleted: previous?.completed.count ?? 0, snapshot: snapshot)
        let now = ProcessInfo.processInfo.systemUptime
        let changedGate = previous?.allMatched != snapshot.allMatched || previous?.completed != snapshot.completed
            || previous?.activeDimension != snapshot.activeDimension || previous?.reliable != snapshot.reliable
        if force || changedGate || now - lastGuidanceSent >= 0.1 {
            lastGuidanceSent = now
            link.send(.guidance(snapshot))
        }
    }

    func announceGuidanceTransition(wasMatched: Bool, previousCompleted: Int, snapshot: GuidanceSnapshot) {
        if snapshot.allMatched && !wasMatched {
            if profile.hapticsEnabled { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            AccessibilityNotification.Announcement(localRole == .photographer ? "Matched. Take the shot." : "\(partnerName) matched your frame").post()
        } else if snapshot.completed.count > previousCompleted {
            if profile.hapticsEnabled { UISelectionFeedbackGenerator().selectionChanged() }
            AccessibilityNotification.Announcement("Matched. \(snapshot.cueText)").post()
        }
    }
}
