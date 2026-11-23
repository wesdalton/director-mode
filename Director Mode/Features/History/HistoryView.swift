import SwiftUI

struct VaultImage: View {
    let vault: MediaVault
    let descriptor: MediaDescriptor?
    let session: SessionID
    var maxPixel: Int = 300
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            DirectorColor.bgElevated
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                DirectorIcon(.image, size: 20).foregroundStyle(DirectorColor.textSecondary)
            }
        }
        .task(id: descriptor?.assetID) {
            guard let descriptor else { return }
            image = await vault.image(descriptor, session: session, maxPixel: maxPixel)
        }
    }
}

struct HistoryView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if model.sessions.isEmpty {
                VStack(spacing: Spacing.x8) {
                    DirectorIcon(.history, size: 32).foregroundStyle(DirectorColor.textSecondary)
                    Text("Your sessions will appear here").directorFont(.headline).foregroundStyle(DirectorColor.textPrimary)
                    Text("Start a session from Home.").directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.sessions) { summary in
                        NavigationLink(value: summary) {
                            HistoryRow(summary: summary, vault: model.vault)
                        }
                        .listRowBackground(DirectorColor.bgSurface)
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(DirectorColor.bgApp)
        .navigationTitle("History")
        .navigationDestination(for: SessionSummary.self) { summary in
            HistoryGalleryLoader(model: model, summary: summary)
        }
        .task { await model.refresh() }
        .refreshable { await model.refresh() }
    }
}

struct HistoryRow: View {
    var summary: SessionSummary
    var vault: MediaVault

    var body: some View {
        HStack(spacing: Spacing.x12) {
            VaultImage(vault: vault, descriptor: summary.firstKeptReview, session: summary.id, maxPixel: 168)
                .frame(width: 56, height: 56)
                .clipShape(.rect(cornerRadius: Radius.photo, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.partnerName).directorFont(.headline).foregroundStyle(DirectorColor.textPrimary).lineLimit(1)
                Text("\(summary.startedAt.formatted(.dateTime.month(.abbreviated).day().year())) · \(summary.keptCount) kept")
                    .directorFont(.caption).foregroundStyle(DirectorColor.textSecondary).monospacedDigit()
                if summary.localPendingEnd || summary.lifecycle == .active {
                    Text("Ended on this phone · will update when reconnected")
                        .directorFont(.caption).foregroundStyle(DirectorColor.amber)
                }
            }
        }
        .padding(.vertical, Spacing.x4)
        .accessibilityElement(children: .combine)
    }
}

struct HistoryGalleryLoader: View {
    let model: AppModel
    let summary: SessionSummary
    @State private var controller: SessionController?
    @State private var failed = false

    var body: some View {
        Group {
            if let controller {
                SessionGalleryView(controller: controller, context: .history, onDone: {})
            } else if failed {
                VStack(spacing: Spacing.x8) {
                    Text("This session isn't available on this phone.").directorFont(.headline)
                    Text("Photo unavailable on this phone").directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(DirectorColor.bgApp)
        .task {
            guard controller == nil, !failed else { return }
            controller = await model.openHistory(summary)
            failed = controller == nil
        }
    }
}
