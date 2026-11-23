import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        @Bindable var profile = model.profile
        Form {
            Section("Profile") {
                NavigationLink {
                    NameEditView(model: model)
                } label: {
                    LabeledRow(label: "Name", value: profile.displayName)
                }
            }
            Section("Sessions") {
                Picker(selection: $profile.defaultRole) {
                    ForEach(SessionRole.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text("Default role").directorFont(.body)
                }
                Picker(selection: $profile.saveDestination) {
                    ForEach(SaveDestination.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text("Save kept photos to").directorFont(.body)
                }
                Toggle(isOn: $profile.hapticsEnabled) {
                    Text("Haptic when matched").directorFont(.body)
                }
                .tint(DirectorColor.amber)
            }
            Section("About") {
                NavigationLink {
                    AboutView()
                } label: {
                    Text("About Director").directorFont(.body)
                }
            }
            #if DIRECTOR_DEMO
            if model.mode == .demo {
                Section("Presentation") {
                    NavigationLink {
                        DemoStateCatalogView(model: model)
                    } label: {
                        Text("Demo states D01–D24").directorFont(.body)
                    }
                }
            }
            #endif
        }
        .scrollContentBackground(.hidden)
        .background(DirectorColor.bgApp)
        .navigationTitle("Settings")
    }
}

struct LabeledRow: View {
    var label: String
    var value: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
        layout {
            Text(label).directorFont(.body).foregroundStyle(DirectorColor.textPrimary)
            if !typeSize.isAccessibilitySize { Spacer() }
            Text(value).directorFont(.body).foregroundStyle(DirectorColor.textSecondary).lineLimit(1)
        }
    }
}

struct NameEditView: View {
    let model: AppModel
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name).directorFont(.body).textContentType(.givenName)
            } footer: {
                Text("1 to 40 characters. Your partner sees the new name right away.").directorFont(.caption)
            }
        }
        .scrollContentBackground(.hidden)
        .background(DirectorColor.bgApp)
        .navigationTitle("Name")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if let valid = SessionCopy.validatedName(name) { model.updateName(valid) }
                    dismiss()
                }
                .disabled(SessionCopy.validatedName(name) == nil)
            }
        }
        .onAppear { name = model.profile.name ?? "" }
    }
}

struct AboutView: View {
    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "Version \(v) (\(b))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.x24) {
                VStack(alignment: .leading, spacing: Spacing.x8) {
                    Text("Director").directorFont(.title)
                    Text(version).directorFont(.caption).foregroundStyle(DirectorColor.textSecondary).monospacedDigit()
                }
                AboutBlock(title: "What it does", text: "Director helps two people take photos together. The Photographer holds the camera. The Subject sees the live view, keeps or deletes each shot, and frames the next one. The Photographer's camera then guides them until the shot matches.")
                AboutBlock(title: "Your data", text: "Photos kept in Director stay on this phone. Save to Photos to keep them outside the app. Phones connect directly over your local network; nothing is uploaded to a server. Director never deletes anything from your Photos library.")
                AboutBlock(title: "Credits", text: "Inter typeface by Rasmus Andersson, SIL Open Font License 1.1. Icons from Lucide, ISC License (portions derived from Feather, MIT). Built with Apple frameworks. AI-assisted implementation; see the project README for attribution.")
            }
            .padding(Spacing.inset)
        }
        .background(DirectorColor.bgApp)
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AboutBlock: View {
    var title: String
    var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.x8) {
            Text(title).directorFont(.headline)
            Text(text).directorFont(.body).foregroundStyle(DirectorColor.textSecondary)
        }
    }
}
