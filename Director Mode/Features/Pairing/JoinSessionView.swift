import AVFoundation
import SwiftUI

struct JoinSessionView: View {
    let model: AppModel
    @State private var scanner = QRScanner()
    @State private var phase: Phase = .checking
    @State private var message: String?
    @State private var connectTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    enum Phase: Equatable { case checking, explain, denied, scanning, connecting, failed }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch phase {
            case .checking:
                ProgressView()
            case .explain:
                permissionCard(title: "Scan your partner's code", text: "Director uses the camera to scan the pairing code on your partner's phone.",
                               primary: "Continue") { Task { await requestCamera() } }
            case .denied:
                permissionCard(title: "Camera access is needed to scan a code", text: "Turn on camera access for Director in Settings, or ask your partner to scan your code instead.",
                               primary: "Open Settings") { SystemSettings.open() }
            case .scanning, .connecting, .failed:
                scannerLayer
            }
            VStack {
                HStack {
                    Button("Cancel") { cancel() }
                        .buttonStyle(.directorText)
                        .padding(.leading, Spacing.x8)
                    Spacer()
                }
                Spacer()
            }
        }
        .task { await checkPermission() }
        .onDisappear {
            connectTask?.cancel()
            Task { await scanner.stop() }
        }
    }

    private var scannerLayer: some View {
        ZStack {
            if model.mode == .live {
                QRScannerView(scanner: scanner).ignoresSafeArea()
            }
            ScanBrackets().frame(width: 260, height: 260)
            VStack(spacing: Spacing.x12) {
                Spacer()
                if phase == .connecting {
                    HStack(spacing: Spacing.x8) {
                        ProgressView().tint(DirectorColor.amber)
                        Text("Connecting…").directorFont(.callout)
                    }
                    .padding(.horizontal, Spacing.x16).frame(minHeight: 52)
                    .background(BannerMaterial(), in: .capsule)
                } else if phase == .failed {
                    VStack(spacing: Spacing.x12) {
                        Text(message ?? "Can't reach your partner").directorFont(.callout).multilineTextAlignment(.center)
                        Button("Retry") { resumeScanning() }.buttonStyle(.directorPrimary).frame(maxWidth: 200)
                    }
                    .padding(Spacing.x16)
                    .background(BannerMaterial(), in: .rect(cornerRadius: Radius.card, style: .continuous))
                } else {
                    Text(message ?? "Point at the code on your partner's phone")
                        .directorFont(.callout).multilineTextAlignment(.center)
                        .padding(.horizontal, Spacing.x16).frame(minHeight: 52)
                        .background(BannerMaterial(), in: .capsule)
                }
                #if DIRECTOR_DEMO
                if model.mode == .demo {
                    Button("Demo: simulate scanning Jess's code") {
                        dismiss()
                        model.demo?.startSession(localRole: .photographer)
                    }
                    .buttonStyle(.directorSecondary)
                }
                #endif
            }
            .foregroundStyle(DirectorColor.textPrimary)
            .padding(Spacing.inset)
        }
    }

    private func permissionCard(title: String, text: String, primary: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: Spacing.x16) {
            DirectorIcon(.camera, size: 32).foregroundStyle(DirectorColor.amber)
            Text(title).directorFont(.title).multilineTextAlignment(.center)
            Text(text).directorFont(.body).foregroundStyle(DirectorColor.textSecondary).multilineTextAlignment(.center)
            Button(primary, action: action).buttonStyle(.directorPrimary)
        }
        .foregroundStyle(DirectorColor.textPrimary)
        .padding(Spacing.x24)
    }

    private func checkPermission() async {
        if model.mode == .demo { phase = .scanning; return }
        #if DIRECTOR_DEMO
        if let url = LiveSmokeHarness.value("-JoinURL") {
            phase = .scanning
            handle(url)
            return
        }
        #endif
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: await startScanning()
        case .notDetermined: phase = .explain
        default: phase = .denied
        }
    }

    private func requestCamera() async {
        if await CameraPermission.request() { await startScanning() } else { phase = .denied }
    }

    private func startScanning() async {
        phase = .scanning
        scanner.onCode = { code in handle(code) }
        scanner.isPaused = false
        do {
            try await scanner.start()
        } catch CameraError.notAuthorized {
            phase = .denied
        } catch {
            message = "The camera is busy or unavailable. Close other camera apps and try again."
            phase = .failed
        }
    }

    private func resumeScanning() {
        message = nil
        Task { await startScanning() }
    }

    private func handle(_ code: String) {
        guard phase == .scanning else { return }
        switch Invitation.parse(code, localPeerID: model.localPeer, now: Date()) {
        case .failure(let error):
            message = Invitation.userMessage(for: error)
        case .success(let invitation):
            scanner.isPaused = true
            phase = .connecting
            message = nil
            connect(invitation)
        }
    }

    private func connect(_ invitation: Invitation) {
        connectTask = Task {
            // Release the scanner's camera before any Photographer camera can start.
            await scanner.stop()
            guard let token = invitation.tokenBytes else { phase = .failed; return }
            let hello = model.makeHello(sessionID: invitation.sessionID, purpose: .invitation(token: invitation.token))
            do {
                let (connection, reply) = try await PSKConnector.connect(serviceName: invitation.serviceName, psk: token, hello: hello)
                if Task.isCancelled {
                    // Cancel lost the race with sessionReady: leave idempotently so the partner isn't left falsely ready.
                    connection.send(.leave)
                    connection.cancel()
                    return
                }
                switch reply {
                case .welcome(let welcome) where welcome.state.sessionID == invitation.sessionID
                    && welcome.state.role(of: model.localPeer) == invitation.joinerRole:
                    if !model.joinSession(connection: connection, welcome: welcome, expectedHost: invitation.hostPeerID,
                                          resumeServiceName: invitation.serviceName + "r") {
                        message = "That code didn't match your partner's phone. Try scanning again."
                        phase = .failed
                    }
                case .reject(let reason):
                    connection.cancel()
                    message = Self.message(for: reason)
                    phase = .failed
                default:
                    connection.cancel()
                    message = "Can't reach your partner"
                    phase = .failed
                }
            } catch is CancellationError {
                return
            } catch {
                message = "Can't reach your partner. Make sure both phones are nearby with Wi-Fi on, then try again."
                phase = .failed
            }
        }
    }

    static func message(for reason: RejectReason) -> String {
        switch reason {
        case .unsupportedVersion: "Update Director on both phones."
        case .invitationExpired, .invitationUsed: "That code expired. Ask your partner to show the new one."
        case .sessionFull, .busy: "Your partner is already in a session."
        default: "Your partner couldn't connect."
        }
    }

    private func cancel() {
        connectTask?.cancel()
        Task { await scanner.stop() }
        dismiss()
    }
}

struct ScanBrackets: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height, l: CGFloat = 36
            Path { p in
                p.move(to: CGPoint(x: 0, y: l)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: l, y: 0))
                p.move(to: CGPoint(x: w - l, y: 0)); p.addLine(to: CGPoint(x: w, y: 0)); p.addLine(to: CGPoint(x: w, y: l))
                p.move(to: CGPoint(x: w, y: h - l)); p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w - l, y: h))
                p.move(to: CGPoint(x: l, y: h)); p.addLine(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: 0, y: h - l))
            }
            .stroke(DirectorColor.amber, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}
