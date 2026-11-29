import SwiftUI

struct PhotographerSessionView: View {
    @Bindable var controller: SessionController

    var body: some View {
        VStack(spacing: 0) {
            SessionBar(partnerName: controller.partnerName, quality: controller.linkQuality, isDemo: controller.isDemo,
                       flash: SessionBar.FlashControl(isOn: controller.flashOn, isEnabled: controller.flashDisabledReason == nil,
                                                      disabledReason: controller.flashDisabledReason, toggle: controller.toggleFlash),
                       onEnd: { controller.endSheetPresented = true })

            ViewportFrame(reservedHeight: 0) { size in
                ZStack(alignment: .top) {
                    cameraLayer(size)
                        .frame(width: size.width, height: size.height)
                    if let snapshot = controller.guidance, controller.state.activeInstruction != nil {
                        LiveCueOverlay(snapshot: snapshot, viewSize: size, showTargetFrameAlways: false)
                    }
                    banner
                        .padding(Spacing.x12)
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-PoseDebug"), let debug = controller.poseDebug, controller.state.activeInstruction != nil {
                        Text(debug).font(.caption2.monospacedDigit()).foregroundStyle(.white)
                            .padding(4).background(.black.opacity(0.6), in: .rect(cornerRadius: 4))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .padding(Spacing.x8)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    #endif
                    if controller.captureFlash {
                        Color.white.opacity(0.6).allowsHitTesting(false)
                    }
                }
            }

            .overlay(alignment: .bottom) {
                SessionToastRegion(controller: controller).padding(.bottom, Spacing.x12)
            }

            VStack(spacing: Spacing.x8) {
                controls
                Text(controller.shutterDisabledReason ?? " ")
                    .directorFont(.caption).foregroundStyle(DirectorColor.textSecondary)
                    .frame(minHeight: 18)
                    .opacity(controller.shutterDisabledReason == nil ? 0 : 1)
            }
            .padding(.top, Spacing.x12)
            .padding(.bottom, Spacing.x8)
        }
        .background(DirectorColor.bgApp)
    }

    @ViewBuilder private func cameraLayer(_ size: CGSize) -> some View {
        if let error = controller.cameraError {
            VStack(spacing: Spacing.x12) {
                DirectorIcon(.camera, size: 32).foregroundStyle(DirectorColor.amber)
                Text(error == .notAuthorized ? "Camera access is needed to take photos" : "The camera isn't available")
                    .directorFont(.headline).multilineTextAlignment(.center)
                HStack(spacing: Spacing.x12) {
                    if error == .notAuthorized {
                        Button("Open Settings") { SystemSettings.open() }.buttonStyle(.directorSecondary)
                    }
                    Button("Retry") { Task { await controller.startCamera() } }.buttonStyle(.directorSecondary)
                }
                .frame(maxWidth: 300)
            }
            .foregroundStyle(DirectorColor.textPrimary)
            .frame(width: size.width, height: size.height)
            .background(DirectorColor.bgSurface)
        } else if let camera = controller.camera {
            switch camera.previewContent {
            case .live(let session):
                CameraPreviewView(session: session) { point in controller.focus(at: point) }
            case .rendered(let renderer):
                RemotePreviewView(renderer: renderer)
            }
            if controller.cameraInterrupted {
                ZStack {
                    DirectorColor.dim
                    Text("Camera paused").directorFont(.headline).foregroundStyle(DirectorColor.textPrimary)
                }
            }
        }
    }

    @ViewBuilder private var banner: some View {
        if let snapshot = controller.guidance, controller.state.activeInstruction != nil {
            CueBanner(icon: snapshot.bannerIcon, text: snapshot.cueText,
                      tone: snapshot.allMatched ? .matched : (snapshot.reliable ? .unmatched : .neutral),
                      dimensions: snapshot.dimensions, completed: snapshot.completed, active: snapshot.activeDimension,
                      allMatched: snapshot.allMatched)
        } else if controller.state.activeInstruction != nil {
            CueBanner(icon: .scanFace, text: "Finding \(controller.partnerName)…", tone: .neutral, dimensions: controller.state.activeInstruction?.dimensions ?? [],
                      completed: [], active: controller.state.activeInstruction?.dimensions.first, allMatched: false)
        } else if let status = SessionCopy.photographerStatus(controller.state, captureInFlight: controller.captureInFlight) {
            CueBanner(icon: controller.state.phase == .editingNextFrame ? .wand : .loader, text: status, tone: .neutral,
                      dimensions: [], completed: [], active: nil, allMatched: false)
        } else if controller.partnerPaused {
            CueBanner(icon: .info, text: "\(controller.partnerName) paused Director", tone: .neutral, dimensions: [], completed: [], active: nil, allMatched: false)
        }
    }

    private var controls: some View {
        HStack {
            CameraThumbnail(image: controller.lastKeptImage, count: controller.state.keptShots.count) {
                controller.activeGalleryPresented = true
            }
            Spacer()
            ShutterButton(mode: shutterMode, action: controller.capture)
                .accessibilityHint(controller.shutterDisabledReason ?? (controller.state.activeInstruction != nil && controller.guidance?.allMatched != true ? "Not matched yet. You can still shoot." : ""))
            Spacer()
            Button {
                // Explain instead of silently ignoring the tap.
                if let reason = controller.zoomDisabledReason { controller.show(Toast(icon: .info, message: reason)) } else { controller.toggleZoom() }
            } label: {
                Text(controller.zoomTwoX ? "2×" : "1×")
                    .font(.custom("Inter-SemiBold", size: 15, relativeTo: .callout)).monospacedDigit()
                    .foregroundStyle(controller.zoomTwoX ? DirectorColor.amber : DirectorColor.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(DirectorColor.bgElevated, in: .circle)
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(PressableStyle())
            .opacity(controller.zoomDisabledReason == nil ? 1 : 0.45)
            .accessibilityLabel("Zoom \(controller.zoomTwoX ? "2 times" : "1 times")")
            .accessibilityHint(controller.zoomDisabledReason ?? "Switches between 1× and 2×")
        }
        .padding(.horizontal, Spacing.x24)
    }

    private var shutterMode: ShutterButton.Mode {
        if !controller.canCapture { return .disabled }
        if controller.state.activeInstruction != nil, controller.guidance?.allMatched == true { return .matched }
        return .ready
    }
}
