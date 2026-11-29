import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $model.selectedTab) {
            Tab("Home", image: "icon-house", value: AppTab.home) {
                NavigationStack { HomeView(model: model) }
            }
            Tab("History", image: "icon-history", value: AppTab.history) {
                NavigationStack(path: $model.historyPath) { HistoryView(model: model) }
            }
            Tab("Settings", image: "icon-settings", value: AppTab.settings) {
                NavigationStack { SettingsView(model: model) }
            }
        }
        .background(DirectorColor.bgApp)
        .fullScreenCover(item: sessionBinding) { controller in
            SessionRootView(controller: controller, app: model)
        }
        .sheet(isPresented: onboardingBinding) {
            OnboardingNameView(model: model)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $model.showStart, onDismiss: { model.updateAvailability() }) {
            StartSessionView(model: model)
        }
        .fullScreenCover(isPresented: $model.showJoin, onDismiss: { model.updateAvailability() }) {
            JoinSessionView(model: model)
        }
        .sheet(item: $model.incomingInvite) { invite in
            IncomingInviteView(model: model, invite: invite)
                .presentationDetents([.medium, .large])
                .interactiveDismissDisabled()
        }
        .task { await model.bootstrap() }
        .onChange(of: scenePhase) { _, phase in
            model.session?.scenePhaseChanged(phase)
            if phase == .active { model.updateAvailability() } else if phase == .background { model.availability.stop() }
        }
        .onChange(of: model.selectedTab) { _, tab in
            model.homeVisible = tab == .home
            model.updateAvailability()
        }
    }

    private var sessionBinding: Binding<SessionController?> {
        // Leaving is explicit (Done / End on this phone); a cascading dismissal must not end the session.
        Binding(get: { model.session }, set: { _ in })
    }

    private var onboardingBinding: Binding<Bool> {
        Binding(get: { model.profile.needsOnboarding }, set: { _ in })
    }
}

struct IncomingInviteView: View {
    let model: AppModel
    let invite: IncomingInvite

    /// The name this phone remembers for that partner, never the raw name the inviter sent.
    private var inviterName: String {
        model.peers.first { $0.id == invite.peer }?.name ?? SessionCopy.validatedName(invite.hello.name) ?? "Your partner"
    }

    var body: some View {
        ScrollView {
        VStack(spacing: Spacing.x24) {
            InitialsAvatar(name: inviterName, size: 64)
            VStack(spacing: Spacing.x8) {
                Text("\(inviterName) wants to start a session").directorFont(.title).multilineTextAlignment(.center)
                Text("You'll be the \(invite.localRole.title).").directorFont(.body).foregroundStyle(DirectorColor.textSecondary)
            }
            VStack(spacing: Spacing.x12) {
                Button("Accept") { model.answerInvite(accept: true) }.buttonStyle(.directorPrimary)
                Button("Decline") { model.answerInvite(accept: false) }.buttonStyle(.directorSecondary)
            }
        }
        .padding(Spacing.x24)
        .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(DirectorColor.bgSurface)
    }
}
