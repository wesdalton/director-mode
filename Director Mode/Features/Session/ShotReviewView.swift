import SwiftUI

struct ShotReviewView: View {
    @Bindable var controller: SessionController
    @State private var drag: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shot = controller.state.currentShot
        VStack(spacing: Spacing.x16) {
            HStack {
                Button("End") { controller.endSheetPresented = true }
                    .buttonStyle(.directorText)
                    .accessibilityLabel("End session")
                Spacer()
            }
            .padding(.horizontal, Spacing.x8)

            VStack(spacing: Spacing.x4) {
                Text("Shot \(shot?.number ?? 0)").directorFont(.title).monospacedDigit()
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Text(subtitle(shot, now: context.date.addingTimeInterval(controller.now().timeIntervalSince(Date())))).directorFont(.caption).foregroundStyle(DirectorColor.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)

            GeometryReader { geo in
                let aspect = shot.map { CGFloat($0.review.pixelHeight) / CGFloat(max($0.review.pixelWidth, 1)) } ?? 4 / 3
                let width = min(geo.size.width - 2 * Spacing.inset, geo.size.height / aspect)
                card(shot, width: width, aspect: aspect)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Text("Swipe left to delete, right to keep").directorFont(.caption).foregroundStyle(DirectorColor.textSecondary)

            HStack(spacing: 64) {
                decisionButton(icon: .trash, label: "Delete") { decide(.deleted) }
                decisionButton(icon: .check, label: "Keep") { decide(.kept) }
            }
            .disabled(controller.pending != nil)
            if controller.pending != nil {
                HStack(spacing: Spacing.x8) {
                    ProgressView().tint(DirectorColor.textSecondary)
                    Text("Updating…").directorFont(.caption).foregroundStyle(DirectorColor.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }

            SessionToastRegion(controller: controller)
        }
        .padding(.vertical, Spacing.x12)
        .foregroundStyle(DirectorColor.textPrimary)
        .background(DirectorColor.bgApp)
    }

    private func subtitle(_ shot: ShotRecord?, now: Date) -> String {
        guard let shot else { return "" }
        let photographer = controller.localRole == .subject ? controller.partnerName : controller.localName
        if now.timeIntervalSince(shot.capturedAt) < 60 { return "Just now · from \(photographer)" }
        return "\(shot.capturedAt.formatted(date: .omitted, time: .shortened)) · from \(photographer)"
    }

    @ViewBuilder private func card(_ shot: ShotRecord?, width: CGFloat, aspect: CGFloat) -> some View {
        let height = width * aspect
        ZStack {
            if let shot, let image = controller.reviewImage(for: shot) {
                Image(uiImage: image).resizable()
            } else {
                DirectorColor.bgSurface
                ProgressView()
            }
            directionHint
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: Radius.card, style: .continuous))
        .offset(x: drag.width)
        .rotationEffect(.degrees(reduceMotion ? 0 : Double(max(-8, min(8, drag.width / width * 16)))))
        .gesture(swipe(width: width))
        .accessibilityElement()
        .accessibilityLabel("Shot \(shot?.number ?? 0)")
        .accessibilityAddTraits(.isImage)
        .accessibilityAction(named: "Keep") { decide(.kept) }
        .accessibilityAction(named: "Delete") { decide(.deleted) }
    }

    @ViewBuilder private var directionHint: some View {
        let progress = min(1, abs(drag.width) / 120)
        if drag.width > 8 {
            hintLabel("Keep", icon: .check).opacity(progress).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if drag.width < -8 {
            hintLabel("Delete", icon: .trash).opacity(progress).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }

    private func hintLabel(_ text: String, icon: DirectorIconName) -> some View {
        HStack(spacing: Spacing.x8) {
            DirectorIcon(icon, size: 20)
            Text(text).directorFont(.headline)
        }
        .foregroundStyle(DirectorColor.textPrimary)
        .padding(.horizontal, Spacing.x12).frame(minHeight: 40)
        .background(DirectorColor.bgSurface.opacity(0.85), in: .capsule)
        .padding(Spacing.x16)
    }

    private func swipe(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard controller.pending == nil else { return }
                drag = CGSize(width: value.translation.width, height: 0)
            }
            .onEnded { value in
                let dx = value.translation.width, dy = value.translation.height
                let velocity = value.velocity.width
                let horizontal = abs(dx) > abs(dy)
                // Commit past 25% of card width, or a clearly directional fast flick.
                let commit = horizontal && (abs(dx) > width * 0.25 || (abs(velocity) > 900 && abs(dx) > 40))
                if commit && controller.pending == nil {
                    decide(dx > 0 ? .kept : .deleted)
                    withAnimation(.easeOut(duration: 0.2)) { drag = CGSize(width: dx > 0 ? width * 1.5 : -width * 1.5, height: 0) }
                } else {
                    withAnimation(.spring(duration: 0.3)) { drag = .zero }
                }
            }
    }

    private func decide(_ decision: ReviewDisposition) {
        controller.review(decision)
        // The card returns unless the authority commits; a rejected/timed-out intent must not look permanent.
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if controller.state.phase == .awaitingDecision { withAnimation(.spring(duration: 0.3)) { drag = .zero } }
        }
    }

    private func decisionButton(icon: DirectorIconName, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: Spacing.x8) {
                DirectorIcon(icon, size: 24)
                    .foregroundStyle(DirectorColor.textPrimary)
                    .frame(width: 64, height: 64)
                    .background(DirectorColor.bgElevated, in: .circle)
                Text(label).directorFont(.callout).foregroundStyle(DirectorColor.textPrimary)
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}
