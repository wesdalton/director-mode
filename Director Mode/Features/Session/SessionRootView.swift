import SwiftUI

struct SessionRootView: View {
    @Bindable var controller: SessionController
    let app: AppModel

    var body: some View {
        ZStack {
            DirectorColor.bgApp.ignoresSafeArea()
            if controller.galleryPresented {
                NavigationStack {
                    SessionGalleryView(controller: controller, context: .ended) { app.leaveSession() }
                }
            } else if controller.localRole == .photographer {
                PhotographerSessionView(controller: controller)
            } else {
                subjectContent
            }
        }
        .animation(.easeInOut(duration: 0.25), value: controller.state.phase)
        .sheet(isPresented: $controller.endSheetPresented) {
            EndSessionSheet(controller: controller)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $controller.activeGalleryPresented) {
            NavigationStack {
                SessionGalleryView(controller: controller, context: .active) { controller.activeGalleryPresented = false }
            }
        }
        .alert(consentTitle, isPresented: consentBinding) {
            Button("Save") { answerConsent(accept: true) }
            Button("Not now", role: .cancel) { answerConsent(accept: false) }
        } message: {
            Text("\(controller.partnerName) asked to save the photos you both kept. Only photos from this session are saved.")
        }
        .overlay(alignment: .top) {
            if controller.linkQuality == .unreachable && controller.state.lifecycle == .active && !controller.galleryPresented {
                UnreachableCard(controller: controller)
                    .padding(.horizontal, Spacing.x16)
                    .padding(.top, 60)
            }
        }
    }

    @ViewBuilder private var subjectContent: some View {
        switch controller.state.phase {
        case .awaitingDecision:
            ShotReviewView(controller: controller)
                .transition(.opacity)
        case .editingNextFrame:
            FrameEditorView(controller: controller)
                .transition(.opacity)
        default:
            SubjectLiveView(controller: controller)
                .transition(.opacity)
        }
    }

    private var consentTitle: String {
        let n = controller.incomingExport?.items.count ?? 0
        return n == 1 ? "Save 1 photo from this session to Photos?" : "Save \(n) photos from this session to Photos?"
    }

    // The alert's own dismissal must not answer for the user; only the buttons do.
    private var consentBinding: Binding<Bool> {
        Binding(get: { controller.incomingExport != nil && !controller.activeGalleryPresented }, set: { _ in })
    }

    private func answerConsent(accept: Bool) {
        guard let request = controller.incomingExport else { return }
        controller.incomingExport = nil
        Task { await controller.respond(to: request, accept: accept) }
    }
}

struct UnreachableCard: View {
    let controller: SessionController

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.x12) {
            HStack(spacing: Spacing.x8) {
                DirectorIcon(.wifiOff, size: 20).foregroundStyle(DirectorColor.amber)
                Text(controller.partnerLeft ? "\(controller.partnerName) left the session" : "Can't reach \(controller.partnerName)")
                    .directorFont(.headline)
            }
            Text("Photos you kept stay on this phone. If both phones can't connect directly, join the same Wi-Fi and retry.")
                .directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
            HStack(spacing: Spacing.x12) {
                if !controller.partnerLeft {
                    Button("Retry") { (controller.link as? LiveSessionLink)?.retryNow() }
                        .buttonStyle(.directorSecondary)
                }
                if controller.localRole == .photographer {
                    // The Photographer holds the session record, so its End is final; the partner catches up later.
                    Button("End session") { controller.requestEnd() }
                        .buttonStyle(.directorPrimary)
                } else {
                    Button("End on this phone") { controller.endOnThisPhone() }
                        .buttonStyle(.directorPrimary)
                }
            }
        }
        .foregroundStyle(DirectorColor.textPrimary)
        .padding(Spacing.x16)
        .background(DirectorColor.bgSurface, in: .rect(cornerRadius: Radius.card, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 8)
    }
}

struct EndSessionSheet: View {
    let controller: SessionController

    var body: some View {
        let warnings = SessionCopy.endWarnings(controller.state, captureInFlight: controller.captureInFlight)
        ScrollView {
        VStack(alignment: .leading, spacing: Spacing.x16) {
            Text("End session?").directorFont(.title)
            Text("You and \(controller.partnerName) will both see the photos you kept.")
                .directorFont(.body).foregroundStyle(DirectorColor.textSecondary)
            ForEach(warnings, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.x8) {
                    DirectorIcon(.info, size: 20).foregroundStyle(DirectorColor.amber)
                    Text(line).directorFont(.callout)
                }
            }
            Spacer(minLength: 0)
            if controller.localRole == .photographer || controller.linkAvailable || controller.isDemo {
                if controller.pending != nil {
                    Text("Your last change is still being sent.").directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
                    Button("Cancel that change") { controller.cancelPending() }
                        .buttonStyle(.directorSecondary)
                }
                Button("End session") { controller.requestEnd() }
                    .buttonStyle(.directorPrimary)
                    .disabled(controller.pending != nil)
            } else if controller.linkQuality == .reconnecting {
                Text("Reconnecting to \(controller.partnerName)… You can end the session once you're connected again.")
                    .directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
                Button("End session") {}
                    .buttonStyle(.directorPrimary)
                    .disabled(true)
            } else {
                Text("\(controller.partnerName)'s phone isn't reachable. Ending here keeps your photos on this phone.")
                    .directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
                Button("End on this phone") { controller.endOnThisPhone() }
                    .buttonStyle(.directorPrimary)
            }
            Button("Keep shooting") { controller.endSheetPresented = false }
                .buttonStyle(.directorSecondary)
        }
        .foregroundStyle(DirectorColor.textPrimary)
        .padding(Spacing.x24)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(DirectorColor.bgSurface)
    }
}

/// Toast region that reserves its own space above the bottom controls and never covers End/Done.
struct SessionToastRegion: View {
    let controller: SessionController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let toast = controller.toast {
                ToastBanner(icon: toast.icon, message: toast.message, actionTitle: toast.action?.title,
                            action: toast.action.map { action in { controller.performToastAction(action) } })
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .id(toast.id)
            }
        }
        .animation(.easeOut(duration: 0.2), value: controller.toast)
        .padding(.horizontal, Spacing.x16)
    }
}

/// Lays out a 3:4 viewport that shrinks before labels are compressed.
struct ViewportFrame<Content: View>: View {
    var reservedHeight: CGFloat
    @ViewBuilder var content: (CGSize) -> Content

    var body: some View {
        GeometryReader { geo in
            let maxW = geo.size.width
            let maxH = max(200, geo.size.height)
            let w = min(maxW, maxH * 3 / 4)
            let size = CGSize(width: w, height: w * 4 / 3)
            content(size)
                .frame(width: size.width, height: size.height)
                .clipped()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
