import SwiftUI

struct SubjectLiveView: View {
    @Bindable var controller: SessionController

    var body: some View {
        VStack(spacing: 0) {
            SessionBar(partnerName: controller.partnerName, quality: controller.linkQuality, isDemo: controller.isDemo, flash: nil,
                       onEnd: { controller.endSheetPresented = true })

            ViewportFrame(reservedHeight: 0) { size in
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    ZStack {
                        RemotePreviewView(renderer: controller.previewRenderer)
                            .frame(width: size.width, height: size.height)
                        if let snapshot = controller.guidance, controller.state.activeInstruction != nil, previewFresh {
                            SubjectTargetOverlay(snapshot: snapshot, viewSize: size, matched: controller.subjectSeesMatch)
                        }
                        if !previewFresh {
                            ZStack {
                                DirectorColor.dim
                                VStack(spacing: Spacing.x8) {
                                    DirectorIcon(controller.previewRenderer.age.isFinite ? .loader : .camera, size: 24)
                                    Text(waitingText)
                                        .directorFont(.headline)
                                }
                                .foregroundStyle(DirectorColor.textPrimary)
                            }
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if controller.showTeaching {
                    TeachingCard(partner: controller.partnerName, isDemo: controller.isDemo) { controller.dismissTeaching() }
                        .padding(Spacing.x16)
                } else {
                    SessionToastRegion(controller: controller).padding(.bottom, Spacing.x12)
                }
            }

            VStack(spacing: Spacing.x8) {
                HStack(spacing: Spacing.x12) {
                    CameraThumbnail(image: controller.lastKeptImage, count: controller.state.keptShots.count) {
                        controller.activeGalleryPresented = true
                    }
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        statusPill
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, Spacing.x16)
            }
            .padding(.vertical, Spacing.x12)
        }
        .background(DirectorColor.bgApp)
    }

    private var previewFresh: Bool { controller.previewRenderer.age <= 0.5 }

    private var waitingText: String {
        if controller.state.phase == .deliveringReview, let shot = controller.state.currentShot { return "Getting Shot \(shot.number)…" }
        return controller.previewRenderer.age.isFinite ? "Live view paused" : "Waiting for \(controller.partnerName)'s camera…"
    }

    @ViewBuilder private var statusPill: some View {
        let partner = controller.partnerName
        if controller.partnerPaused {
            SubjectStatusPill(text: "\(partner) paused Director")
        } else if controller.state.activeInstruction != nil, let g = controller.guidance {
            if controller.subjectSeesMatch {
                SubjectStatusPill(text: "\(partner): matched", matched: true)
            } else if !g.reliable || controller.previewRenderer.age > 0.5 || ProcessInfo.processInfo.systemUptime - controller.guidanceReceivedUptime > 0.5 {
                SubjectStatusPill(text: "\(partner): \(g.issue == .findingSubject ? "finding you…" : "hold steady")",
                                  dimensions: g.dimensions, completed: g.completed, active: g.activeDimension)
            } else {
                SubjectStatusPill(text: "\(partner): \(g.cueText.lowercased())", dimensions: g.dimensions, completed: g.completed, active: g.activeDimension)
            }
        } else if controller.state.activeInstruction != nil {
            SubjectStatusPill(text: "Sent to \(partner)", dimensions: controller.state.activeInstruction?.dimensions ?? [], completed: [],
                              active: controller.state.activeInstruction?.dimensions.first)
        } else if controller.state.phase == .deliveringReview, let shot = controller.state.currentShot {
            SubjectStatusPill(text: "Shot \(shot.number) is on its way…")
        } else {
            SubjectStatusPill(text: "\(partner) is ready to shoot")
        }
    }
}

/// Requested frame transformed into the current live image (Subject view).
struct SubjectTargetOverlay: View {
    var snapshot: GuidanceSnapshot
    var viewSize: CGSize
    var matched: Bool

    var body: some View {
        let map = CanonicalMapping(imageSize: snapshot.imageSize, viewSize: viewSize)
        ZStack(alignment: .topLeading) {
            if matched {
                FrameOutline(points: map.corners(.identity(for: snapshot.imageSize)).map { CGPoint(x: min(max($0.x, 2), viewSize.width - 2), y: min(max($0.y, 2), viewSize.height - 2)) },
                             color: DirectorColor.cueMatched, dashed: false, lineWidth: 3)
            } else if let frame = snapshot.liveFrame {
                let pts = map.corners(frame)
                FrameOutline(points: pts, color: DirectorColor.cueUnmatched, dashed: true)
                    .opacity(snapshot.reliable ? 1 : 0.4)
                CueTag(text: "NEXT SHOT", color: DirectorColor.cueUnmatched)
                    .position(x: min(max(pts[0].x + 44, 52), viewSize.width - 52), y: min(max(pts[0].y + 14, 16), viewSize.height - 16))
            }
        }
        .frame(width: viewSize.width, height: viewSize.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TeachingCard: View {
    var partner: String
    var isDemo: Bool
    var dismiss: () -> Void

    var body: some View {
        ScrollView {
            content
        }
        .scrollBounceBehavior(.basedOnSize)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: 420)
        .background(DirectorColor.bgSurface, in: .rect(cornerRadius: Radius.card, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 8)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.x12) {
            Text(isDemo ? "When Tom takes a photo, it shows up here. Frame your next shot on it, and Tom's camera will guide him."
                        : "When \(partner) takes a photo, it shows up here. Frame your next shot on it, and their camera will guide them.")
                .directorFont(.body).foregroundStyle(DirectorColor.textPrimary)
            Button("Got it", action: dismiss).buttonStyle(.directorPrimary)
        }
        .padding(Spacing.x16)
    }
}
