import SwiftUI

struct HomeView: View {
    @Bindable var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.x24) {
                VStack(alignment: .leading, spacing: Spacing.x4) {
                    Text("Director").directorFont(.callout).foregroundStyle(DirectorColor.amber)
                    Text("Hi, \(model.profile.displayName)").directorFont(.largeTitle).foregroundStyle(DirectorColor.textPrimary)
                        .lineLimit(2)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)

                if let banner = model.banner {
                    ToastBanner(icon: banner.icon, message: banner.message, actionTitle: "OK") { model.banner = nil }
                }

                if model.hasActiveSession, let session = model.session {
                    Button("Return to session with \(session.partnerName)") { model.session = session }
                        .buttonStyle(.directorPrimary)
                } else {
                    VStack(spacing: Spacing.x12) {
                        ActionCard(icon: .qrCode, title: "Start a session", subtitle: "Show a code for your partner to scan", prominent: true) {
                            model.showStart = true
                        }
                        ActionCard(icon: .scanLine, title: "Join a session", subtitle: "Scan the code on your partner's phone", prominent: false) {
                            model.showJoin = true
                        }
                    }
                }

                RecentPartnersSection(model: model)
            }
            .padding(.horizontal, Spacing.inset)
            .padding(.vertical, Spacing.x16)
        }
        .background(DirectorColor.bgApp)
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await model.refresh() }
    }
}

struct RecentPartnersSection: View {
    @Bindable var model: AppModel

    private var available: [PeerSummary] {
        model.mode == .demo ? model.peers : model.peers.filter { model.availability.available.contains($0.id) }
    }

    private var offline: [PeerSummary] {
        model.mode == .demo ? [] : model.peers.filter { !model.availability.available.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.x12) {
            SectionHeader(title: "Recent")
            if model.peers.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.x4) {
                    Text("No recent partners yet").directorFont(.headline).foregroundStyle(DirectorColor.textPrimary)
                    Text("Start a session to take photos together.").directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
                }
                .padding(Spacing.x16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DirectorColor.bgSurface, in: .rect(cornerRadius: Radius.card, style: .continuous))
            } else {
                if !available.isEmpty {
                    PartnerGroup(model: model, peers: available, canPair: true)
                }
                if !offline.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.x8) {
                        SectionHeader(title: "Offline")
                        PartnerGroup(model: model, peers: offline, canPair: false)
                        Text("Not discoverable now. Show your code to start a session.")
                            .directorFont(.caption).foregroundStyle(DirectorColor.textSecondary)
                    }
                }
            }
        }
    }
}

struct PartnerGroup: View {
    @Bindable var model: AppModel
    var peers: [PeerSummary]
    var canPair: Bool

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(peers.enumerated()), id: \.element.id) { index, peer in
                if index > 0 { Divider().overlay(DirectorColor.border).padding(.leading, 72) }
                PartnerRow(peer: peer, canPair: canPair && !model.hasActiveSession, isPairing: model.pairingPeer == peer.id) {
                    if model.mode == .demo {
                        #if DIRECTOR_DEMO
                        model.demo?.startSession(localRole: model.profile.defaultRole)
                        #endif
                    } else {
                        model.pair(with: peer)
                    }
                } showCode: {
                    model.showStart = true
                }
            }
        }
        .background(DirectorColor.bgSurface, in: .rect(cornerRadius: Radius.card, style: .continuous))
    }
}

struct PartnerRow: View {
    var peer: PeerSummary
    var canPair: Bool
    var isPairing: Bool
    var pair: () -> Void
    var showCode: () -> Void

    var body: some View {
        HStack(spacing: Spacing.x12) {
            InitialsAvatar(name: peer.name)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.name).directorFont(.headline).foregroundStyle(DirectorColor.textPrimary).lineLimit(1)
                Text("\(peer.lastSessionAt.formatted(.dateTime.month(.abbreviated).day())) · \(peer.lastKeptCount) kept")
                    .directorFont(.caption).foregroundStyle(DirectorColor.textSecondary).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Spacing.x8)
            if canPair {
                Button(isPairing ? "Waiting…" : "Pair", action: pair)
                    .buttonStyle(DirectorButtonStyle(kind: .secondary))
                    .fixedSize()
                    .disabled(isPairing)
                    .accessibilityLabel(isPairing ? "Waiting for \(peer.name)" : "Pair with \(peer.name)")
            } else {
                Button("Show code", action: showCode)
                    .buttonStyle(.directorText)
                    .fixedSize()
                    .accessibilityLabel("Show your code to \(peer.name)")
            }
        }
        .padding(.horizontal, Spacing.x16)
        .padding(.vertical, Spacing.x12)
    }
}

struct OnboardingNameView: View {
    let model: AppModel
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.x24) {
            VStack(alignment: .leading, spacing: Spacing.x8) {
                Text("Director").directorFont(.callout).foregroundStyle(DirectorColor.amber)
                Text("What should we call you?").directorFont(.title).foregroundStyle(DirectorColor.textPrimary)
                Text("Your partner sees this name during a session. It stays on this phone.")
                    .directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
            }
            TextField("Name", text: $name)
                .directorFont(.body)
                .textContentType(.givenName)
                .submitLabel(.continue)
                .focused($focused)
                .padding(Spacing.x16)
                .background(DirectorColor.bgElevated, in: .rect(cornerRadius: Radius.button, style: .continuous))
                .onSubmit(save)
            if !name.isEmpty && SessionCopy.validatedName(name) == nil {
                Text("Use 1 to 40 characters.").directorFont(.caption).foregroundStyle(DirectorColor.textSecondary)
            }
            Spacer()
            Button("Continue", action: save)
                .buttonStyle(.directorPrimary)
                .disabled(SessionCopy.validatedName(name) == nil)
        }
        .padding(Spacing.x24)
        .background(DirectorColor.bgSurface)
        .presentationDetents([.medium, .large])
        .onAppear { focused = true }
    }

    private func save() {
        guard let valid = SessionCopy.validatedName(name) else { return }
        model.updateName(valid)
    }
}
