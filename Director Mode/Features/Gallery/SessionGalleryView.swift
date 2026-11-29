import SwiftUI

enum GalleryContext { case active, ended, history }

struct SessionGalleryView: View {
    @Bindable var controller: SessionController
    var context: GalleryContext
    var onDone: () -> Void
    @State private var shareItems: [URL]?
    @State private var confirmLeave = false
    @State private var selected: ShotID?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var shots: [ShotRecord] { controller.state.keptShots }

    private var title: String {
        "\(controller.isDemo ? "Rooftop" : "Session") with \(controller.partnerName)"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.x16) {
                    VStack(alignment: .leading, spacing: Spacing.x4) {
                        Text(title).directorFont(.title).lineLimit(2)
                        Text("\(controller.state.startedAt.formatted(date: .abbreviated, time: .omitted)) · \(SessionCopy.keptSummary(kept: shots.count, captured: controller.state.capturedCount))")
                            .directorFont(.callout).foregroundStyle(DirectorColor.textSecondary).monospacedDigit()
                        if controller.localPendingEnd {
                            Text("Ended on this phone · \(controller.partnerName)'s phone will update when you reconnect")
                                .directorFont(.caption).foregroundStyle(DirectorColor.amber)
                        }
                    }
                    if shots.isEmpty {
                        VStack(spacing: Spacing.x8) {
                            DirectorIcon(.image, size: 32).foregroundStyle(DirectorColor.textSecondary)
                            Text("No photos kept").directorFont(.headline)
                            Text("Only photos you keep appear here").directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Spacing.x32)
                    } else {
                        LazyVGrid(columns: columns, spacing: 2) {
                            ForEach(shots) { shot in
                                Button { selected = shot.id } label: {
                                    GalleryCell(controller: controller, shot: shot)
                                }
                                .buttonStyle(PressableStyle(scale: 0.98))
                                .accessibilityLabel("Shot \(shot.number), \(shot.capturedAt.formatted(date: .omitted, time: .shortened))")
                            }
                        }
                        .clipShape(.rect(cornerRadius: Radius.photo, style: .continuous))
                    }
                }
                .padding(Spacing.inset)
            }
            bottomBar
        }
        .foregroundStyle(DirectorColor.textPrimary)
        .background(DirectorColor.bgApp)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selected) { id in
            PhotoDetailView(controller: controller, initial: id)
        }
        .onAppear {
            if let initial = controller.galleryInitialSelection {
                controller.galleryInitialSelection = nil
                selected = initial
            }
        }
        .onDisappear {
            // A new review can close the active gallery; reopen it where the user was (§7.4).
            if context == .active, let selected { controller.galleryInitialSelection = selected }
        }
        .toolbar {
            switch context {
            case .ended:
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if controller.unacknowledgedKeptCount > 0 || controller.missingKeptOriginals > 0 { confirmLeave = true } else { onDone() }
                    }
                }
            case .active:
                ToolbarItem(placement: .cancellationAction) {
                    Button(controller.localRole == .photographer ? "Back to camera" : "Back to session", action: onDone)
                }
            case .history:
                ToolbarItem(placement: .principal) { EmptyView() }
            }
        }
        .confirmationDialog("Photos are still transferring", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Stay", role: .cancel) {}
            Button("Leave for now") { onDone() }
        } message: {
            Text("Leaving stops the transfer to \(controller.partnerName)'s phone. Photos already kept stay on this phone.")
        }
        .sheet(isPresented: Binding(get: { shareItems != nil }, set: { if !$0 { shareItems = nil } })) {
            if let items = shareItems { ShareSheet(items: items) { _ in shareItems = nil } }
        }
    }

    private var columns: [GridItem] {
        typeSize.isAccessibilitySize ? Array(repeating: GridItem(.flexible(), spacing: 2), count: 2)
            : Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)
    }

    private var bottomBar: some View {
        VStack(spacing: Spacing.x8) {
            SessionToastRegion(controller: controller)
            if controller.missingKeptOriginals > 0 {
                Text(controller.link is OfflineLink
                     ? "\(controller.missingKeptOriginals) original\(controller.missingKeptOriginals == 1 ? " isn't" : "s aren't") on this phone"
                     : "\(controller.missingKeptOriginals) original\(controller.missingKeptOriginals == 1 ? " is" : "s are") still transferring")
                    .directorFont(.caption).foregroundStyle(DirectorColor.textSecondary)
            }
            HStack(spacing: Spacing.x12) {
                Button(controller.saveTitle(forCount: shots.count)) {
                    Task { await controller.startExport(shots) }
                }
                .buttonStyle(.directorPrimary)
                .disabled(shots.isEmpty || controller.missingKeptOriginals > 0 || controller.isSaving)
                .accessibilityHint("Saves all \(shots.count) kept photos")
                Button {
                    Task { shareItems = await controller.shareURLs(for: shots) }
                } label: {
                    DirectorIcon(.share, size: 24).frame(width: 52, height: 52)
                        .background(DirectorColor.bgElevated, in: .rect(cornerRadius: Radius.button, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .disabled(shots.isEmpty || controller.missingKeptOriginals > 0)
                .accessibilityLabel("Share kept photos")
            }
        }
        .padding(.horizontal, Spacing.inset)
        .padding(.vertical, Spacing.x12)
        .background(DirectorColor.bgApp)
    }
}

struct GalleryCell: View {
    let controller: SessionController
    let shot: ShotRecord

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                VaultImage(vault: controller.vault, descriptor: shot.review, session: controller.state.sessionID, maxPixel: 400)
            }
            .overlay(alignment: .bottomLeading) {
                if !controller.availableOriginals.contains(shot.original.assetID) {
                    Text("Transferring").directorFont(.tag).foregroundStyle(DirectorColor.textPrimary)
                        .padding(4).background(DirectorColor.bgSurface.opacity(0.85), in: .rect(cornerRadius: 4))
                        .padding(4)
                }
            }
            .clipped()
    }
}

struct PhotoDetailView: View {
    @Bindable var controller: SessionController
    @State private var current: ShotID
    @State private var shareItems: [URL]?
    @State private var zoom: CGFloat = 1

    init(controller: SessionController, initial: ShotID) {
        self.controller = controller
        _current = State(initialValue: initial)
    }

    private var shots: [ShotRecord] { controller.state.keptShots }
    private var currentShot: ShotRecord? { shots.first { $0.id == current } }

    var body: some View {
        VStack(spacing: Spacing.x12) {
            TabView(selection: $current) {
                ForEach(shots) { shot in
                    ZoomablePhoto(controller: controller, shot: shot, zoom: shot.id == current ? $zoom : .constant(1))
                        .tag(shot.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // While zoomed, dragging pans the photo instead of paging.
            .scrollDisabled(zoom > 1)
            .onChange(of: current) { zoom = 1 }

            if shots.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Spacing.x4) {
                            ForEach(shots) { shot in
                                Button { withAnimation { current = shot.id } } label: {
                                    VaultImage(vault: controller.vault, descriptor: shot.review, session: controller.state.sessionID, maxPixel: 160)
                                        .frame(width: 48, height: 48)
                                        .clipShape(.rect(cornerRadius: 8, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(shot.id == current ? DirectorColor.amber : .clear, lineWidth: 2))
                                }
                                .buttonStyle(PressableStyle())
                                .id(shot.id)
                                .accessibilityLabel("Shot \(shot.number)")
                                .accessibilityAddTraits(shot.id == current ? .isSelected : [])
                            }
                        }
                        .padding(.horizontal, Spacing.inset)
                    }
                    .onChange(of: current) { _, id in withAnimation { proxy.scrollTo(id, anchor: .center) } }
                }
            }

            VStack(spacing: Spacing.x8) {
                SessionToastRegion(controller: controller)
                Button(controller.saveTitle(forCount: 1)) {
                    if let shot = currentShot { Task { await controller.startExport([shot]) } }
                }
                .buttonStyle(.directorPrimary)
                .disabled(controller.isSaving || (currentShot.map { !controller.availableOriginals.contains($0.original.assetID) } ?? true))
                .accessibilityLabel(controller.effectiveDestination == .bothPhones ? "Save this photo to both phones" : "Save this photo to this phone")
            }
            .padding(.horizontal, Spacing.inset)
            .padding(.bottom, Spacing.x12)
        }
        .background(DirectorColor.bgApp)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if let shot = currentShot {
                    VStack(spacing: 0) {
                        Text(shot.capturedAt.formatted(date: .abbreviated, time: .omitted)).directorFont(.headline)
                        Text(shot.capturedAt.formatted(date: .omitted, time: .shortened)).directorFont(.caption)
                            .foregroundStyle(DirectorColor.textSecondary)
                    }
                    .monospacedDigit()
                    .accessibilityElement(children: .combine)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if let shot = currentShot { Task { shareItems = await controller.shareURLs(for: [shot]) } }
                } label: {
                    DirectorIcon(.share, size: 22)
                }
                .accessibilityLabel("Share this photo")
            }
        }
        .sheet(isPresented: Binding(get: { shareItems != nil }, set: { if !$0 { shareItems = nil } })) {
            if let items = shareItems { ShareSheet(items: items) { _ in shareItems = nil } }
        }
    }
}

struct ZoomablePhoto: View {
    let controller: SessionController
    let shot: ShotRecord
    @Binding var zoom: CGFloat
    @State private var baseZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        let descriptor = controller.availableOriginals.contains(shot.original.assetID) ? shot.original : shot.review
        VaultImage(vault: controller.vault, descriptor: descriptor, session: controller.state.sessionID, maxPixel: 2048, contentMode: .fit)
            .scaleEffect(zoom)
            .offset(offset)
            .gesture(
                MagnifyGesture()
                    .onChanged { zoom = max(1, min(4, baseZoom * $0.magnification)) }
                    .onEnded { _ in baseZoom = zoom; if zoom <= 1.01 { reset() } }
            )
            .simultaneousGesture(zoom > 1 ? DragGesture()
                .onChanged { offset = CGSize(width: baseOffset.width + $0.translation.width, height: baseOffset.height + $0.translation.height) }
                .onEnded { _ in baseOffset = offset } : nil)
            .onTapGesture(count: 2) { withAnimation { reset() } }
            .onChange(of: zoom) { _, value in if value == 1 { offset = .zero; baseOffset = .zero; baseZoom = 1 } }
            .padding(.horizontal, Spacing.x8)
            .accessibilityLabel("Shot \(shot.number)")
            .accessibilityAddTraits(.isImage)
    }

    private func reset() {
        zoom = 1; baseZoom = 1; offset = .zero; baseOffset = .zero
    }
}

extension SessionController {
    /// Only this phone's in-flight writes lock the Save buttons; a partner who never answers doesn't.
    var isSaving: Bool { !savingBatches.isEmpty }

    var missingKeptOriginals: Int {
        state.keptShots.filter { !availableOriginals.contains($0.original.assetID) }.count
    }

    var unacknowledgedKeptCount: Int {
        guard localRole == .photographer, !partnerLeft, linkQuality != .unreachable else { return 0 }
        let kept = Set(state.keptShots.map(\.original.assetID))
        return unacknowledged.keys.filter(kept.contains).count
    }
}
