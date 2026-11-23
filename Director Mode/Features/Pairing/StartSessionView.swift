import SwiftUI

struct StartSessionView: View {
    let model: AppModel
    @State private var host: InvitationHost?
    @State private var role: SessionRole = .subject
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Spacing.x24) {
                    VStack(alignment: .leading, spacing: Spacing.x8) {
                        Text("I'm the").directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
                        Picker("Role", selection: $role) {
                            ForEach(SessionRole.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityLabel("Your role")
                    }

                    qrCard

                    Text("Ask your partner to open Director and tap Join a session.")
                        .directorFont(.body).foregroundStyle(DirectorColor.textSecondary)
                        .multilineTextAlignment(.center)

                    statusView

                    #if DIRECTOR_DEMO
                    if model.mode == .demo {
                        Button("Demo: partner scans this code") {
                            dismiss()
                            model.demo?.startSession(localRole: role)
                        }
                        .buttonStyle(.directorSecondary)
                    }
                    #endif
                }
                .padding(Spacing.inset)
            }
            .background(DirectorColor.bgSurface)
            .navigationTitle("Start a session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancel() }
                }
            }
        }
        .task { begin() }
        .onChange(of: role) { _, newRole in host?.setRole(newRole) }
        .onDisappear { if model.session == nil { host?.cancel() } }
    }

    @ViewBuilder private var qrCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Color.white)
            if model.mode == .live, let image = host?.qrImage {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(Spacing.x16)
                    .accessibilityLabel("Pairing code")
            } else if model.mode == .demo {
                DirectorIcon(.qrCode, size: 120).foregroundStyle(DirectorColor.bgApp)
                    .accessibilityLabel("Demo pairing code")
            } else {
                ProgressView()
            }
        }
        .frame(width: 240, height: 240)
        .id(host?.invitation.serviceName)
        .transition(.opacity)
    }

    @ViewBuilder private var statusView: some View {
        switch host?.status ?? .starting {
        case .starting, .waiting:
            HStack(spacing: Spacing.x8) {
                ProgressView().tint(DirectorColor.textSecondary)
                Text("Waiting for your partner…").directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
            }
        case .connecting:
            HStack(spacing: Spacing.x8) {
                ProgressView().tint(DirectorColor.amber)
                Text("Connecting…").directorFont(.callout).foregroundStyle(DirectorColor.textPrimary)
            }
        case .failed(let error):
            VStack(spacing: Spacing.x12) {
                Text(error == .localNetworkDenied ? "Director needs Local Network access to reach your partner." : "Couldn't start the code.")
                    .directorFont(.callout).foregroundStyle(DirectorColor.textPrimary).multilineTextAlignment(.center)
                HStack(spacing: Spacing.x12) {
                    if error == .localNetworkDenied {
                        Button("Open Settings") { SystemSettings.open() }.buttonStyle(.directorSecondary)
                    }
                    Button("Retry") { host?.rotate() }.buttonStyle(.directorSecondary)
                }
            }
        }
    }

    private func begin() {
        role = model.profile.defaultRole
        guard model.mode == .live, host == nil, !model.hasActiveSession else { return }
        model.availability.stop()
        let h = InvitationHost(localPeer: model.localPeer, role: role)
        h.onAuthenticated = { [weak h] connection, hello, invitation in
            h?.finish()
            model.hostSession(connection: connection, hello: hello, sessionID: invitation.sessionID,
                              localRole: invitation.starterRole, resumeServiceName: invitation.serviceName + "r")
        }
        h.start()
        host = h
    }

    private func cancel() {
        host?.cancel()
        dismiss()
    }
}
