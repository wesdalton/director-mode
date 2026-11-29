import SwiftUI

struct FrameEditorView: View {
    @Bindable var controller: SessionController
    /// Gesture-start snapshots reset automatically when a gesture ends or is cancelled.
    @GestureState private var dragSession: DragSession?
    @GestureState private var pinchStart: FrameTransform?
    @State private var dialStart: FrameTransform?
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum GestureMode { case corner(Int, Point2), move }
    private struct DragSession { var start: FrameTransform; var mode: GestureMode? }
    private let margin: CGFloat = 0.2

    var body: some View {
        GeometryReader { geo in
            let imageWidth = imageWidth(for: geo.size, aspect: photoAspect)
            ScrollView {
                content(imageWidth: imageWidth)
                    .padding(.horizontal, Spacing.inset)
                    .padding(.vertical, Spacing.x8)
            }
            // Scrolls whenever the content is taller than the screen (small phones, large text); drags that
            // start on the photo still edit the frame.
            .scrollBounceBehavior(.basedOnSize)
        }
        // The toast gets its own space instead of covering Send / Shoot again.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SessionToastRegion(controller: controller).padding(.bottom, Spacing.x8)
        }
        .foregroundStyle(DirectorColor.textPrimary)
        .background(DirectorColor.bgApp)
    }

    /// Height ÷ width of the actual reference photo (3:4 portrait is 4/3).
    private var photoAspect: CGFloat {
        guard let d = controller.draft, d.size.width > 0, d.size.height > 0 else { return 4 / 3 }
        return d.size.height / d.size.width
    }

    private func imageWidth(for size: CGSize, aspect: CGFloat) -> CGFloat {
        if typeSize.isAccessibilitySize { return min(240, (size.width - 2 * Spacing.inset) / (1 + 2 * margin)) }
        let reserved: CGFloat = 372
        let byHeight = (size.height - reserved) / (1 + 2 * margin) / aspect
        let byWidth = (size.width - 2 * Spacing.inset) / (1 + 2 * margin)
        return max(150, min(260, byHeight, byWidth))
    }

    @ViewBuilder private func content(imageWidth: CGFloat) -> some View {
        let photographer = controller.partnerName
        VStack(alignment: .leading, spacing: Spacing.x12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Frame your next shot").directorFont(.title).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("End") { controller.endSheetPresented = true }
                    .buttonStyle(.directorText)
                    .accessibilityLabel("End session")
            }
            Text("Shot \(controller.state.currentShot?.number ?? 0) won't change. \(photographer)'s camera will follow this frame.")
                .directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let draft = controller.draft {
                canvas(draft, imageWidth: imageWidth)
                    .frame(maxWidth: .infinity)

                HStack(spacing: Spacing.x12) {
                    RotateDial(theta: draft.frame.theta, onChange: { newTheta in
                        guard let current = controller.draft else { return }
                        // Rotate from the drag-start frame so turning back restores the same frame.
                        let start = dialStart ?? current.frame
                        dialStart = start
                        controller.updateDraftFrame(FrameGeometry.rotated(start, to: newTheta, in: current.size))
                    }, onEnd: { dialStart = nil })
                    Button {
                        controller.autoFrame()
                    } label: {
                        HStack(spacing: Spacing.x8) {
                            DirectorIcon(.wand, size: 20)
                            Text("Auto-frame").directorFont(.callout)
                        }
                        .padding(.horizontal, Spacing.x12)
                        .frame(minHeight: 44)
                        .background(DirectorColor.bgElevated, in: .rect(cornerRadius: Radius.button, style: .continuous))
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(!draft.detectionFinished)
                    .accessibilityHint("Suggests a frame around the person. You review it before sending.")
                }

                instructionPreview(draft, photographer: photographer)

                if let message = draft.message {
                    Text(message).directorFont(.callout).foregroundStyle(DirectorColor.amber)
                        .accessibilityAddTraits(.updatesFrequently)
                }

                VStack(spacing: Spacing.x4) {
                    Button(controller.pending != nil ? "Sending…" : "Send to \(photographer)") { controller.sendInstruction() }
                        .buttonStyle(.directorPrimary)
                        .disabled(controller.sendDisabledReason != nil)
                    if let reason = controller.sendDisabledReason, draft.plan.hasMeaningfulChange || controller.pending != nil {
                        Text(reason).directorFont(.caption).foregroundStyle(DirectorColor.textSecondary)
                    }
                }
                Button("Shoot again, no changes") { controller.resumeWithoutInstructions() }
                    .buttonStyle(.directorText)
                    .frame(maxWidth: .infinity)
                    .disabled(controller.pending != nil)
            }
        }
    }

    // MARK: Canvas

    @ViewBuilder private func canvas(_ draft: FrameDraft, imageWidth: CGFloat) -> some View {
        // The photo box uses the photo's own proportions, so the starting frame sits on its four corners.
        let imageHeight = imageWidth * (draft.size.height / max(draft.size.width, 1))
        let panel = CGSize(width: imageWidth * (1 + 2 * margin), height: imageHeight * (1 + 2 * margin))
        let map = CanonicalMapping(imageSize: draft.size, viewSize: CGSize(width: imageWidth, height: imageHeight),
                                   origin: CGPoint(x: imageWidth * margin, y: imageHeight * margin))
        canvasLayers(draft, map: map, panel: panel)
            .frame(width: panel.width, height: panel.height)
            .clipShape(.rect(cornerRadius: Radius.photo, style: .continuous))
            .contentShape(.rect)
            .highPriorityGesture(dragGesture(draft: draft, map: map))
            .simultaneousGesture(pinchTwistGesture(map: map))
            .modifier(FrameAccessibility(draft: draft, controller: controller))
    }

    @ViewBuilder private func canvasLayers(_ draft: FrameDraft, map: CanonicalMapping, panel: CGSize) -> some View {
        let corners = map.corners(draft.frame)
        ZStack(alignment: .topLeading) {
            HatchPattern()
            referenceImage(width: map.viewSize.width, height: map.viewSize.height)
                .offset(x: map.origin.x, y: map.origin.y)
            DimOutside(corners: corners, panel: panel)
            FrameOutline(points: corners, color: DirectorColor.amber, dashed: true)
            CueTag(text: draft.isProvisional ? "NEXT SHOT · PROVISIONAL" : "NEXT SHOT", color: DirectorColor.amber)
                .position(tagPosition(corners, panel: panel))
                .allowsHitTesting(false)
            CornerHandles(corners: corners)
            if draft.selectingCandidate || (draft.candidates.count > 1 && draft.detectionFinished && draft.isProvisional) {
                CandidateOverlay(candidates: draft.candidates, map: map) { controller.selectReference($0) }
            }
        }
    }

    @ViewBuilder private func referenceImage(width: CGFloat, height: CGFloat) -> some View {
        Group {
            if let shot = controller.state.currentShot, let image = controller.reviewImage(for: shot) {
                Image(uiImage: image).resizable()
            } else {
                DirectorColor.bgSurface
            }
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    private func tagPosition(_ corners: [CGPoint], panel: CGSize) -> CGPoint {
        let p = corners[0]
        return CGPoint(x: min(max(p.x + 44, 48), panel.width - 48), y: min(max(p.y + 14, 12), panel.height - 12))
    }

    private func dragGesture(draft: FrameDraft, map: CanonicalMapping) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($dragSession) { value, session, _ in
                // Two-finger pinch/twist owns the frame while it is active.
                guard pinchStart == nil, let current = controller.draft else { return }
                if session == nil {
                    let corners = map.corners(current.frame)
                    var mode: GestureMode?
                    if let i = corners.indices.min(by: { dist(corners[$0], value.startLocation) < dist(corners[$1], value.startLocation) }),
                       dist(corners[i], value.startLocation) <= 22 {
                        mode = .corner(i, FrameGeometry.corners(of: current.frame, in: current.size)[i])
                    } else if PolygonShape(points: corners).path(in: .zero).contains(value.startLocation) {
                        mode = .move
                    }
                    session = DragSession(start: current.frame, mode: mode)
                }
                guard let s = session, let mode = s.mode else { return }
                let delta = map.imageDelta(value.translation)
                switch mode {
                case .corner(let index, let startCorner):
                    controller.updateDraftFrame(FrameGeometry.resized(s.start, cornerIndex: index, dragTo: startCorner + delta, in: current.size))
                case .move:
                    controller.updateDraftFrame(FrameGeometry.translated(s.start, by: delta, in: current.size))
                }
            }
    }

    /// Pinch and twist as one transaction from one start snapshot (§13.2).
    private func pinchTwistGesture(map: CanonicalMapping) -> some Gesture {
        MagnifyGesture().simultaneously(with: RotateGesture())
            .updating($pinchStart) { value, start, _ in
                guard let current = controller.draft else { return }
                let origin = start ?? current.frame
                start = origin
                var frame = origin
                if let magnify = value.first {
                    frame = FrameGeometry.scaled(origin, by: magnify.magnification, around: map.image(magnify.startLocation), in: current.size)
                }
                if let rotate = value.second {
                    frame = FrameGeometry.rotated(frame, to: origin.theta + rotate.rotation.radians, in: current.size)
                }
                controller.updateDraftFrame(frame)
            }
    }

    private func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    // MARK: Instruction preview

    @ViewBuilder private func instructionPreview(_ draft: FrameDraft, photographer: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.x8) {
            Text("\(photographer) will be told").directorFont(.callout).foregroundStyle(DirectorColor.textSecondary)
            let chips = draft.plan.chips
            if chips.isEmpty {
                Text("Drag a corner to resize · Drag inside to move · Drag past an edge to show more")
                    .directorFont(.caption).foregroundStyle(DirectorColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                FlowLayout(spacing: Spacing.x8) {
                    ForEach(Array(chips.enumerated()), id: \.element.id) { index, chip in
                        DirectionChipView(number: index + 1, text: chip.text) { controller.removeDirection(chip.dimension) }
                    }
                }
            }
        }
    }
}

struct DirectionChipView: View {
    var number: Int
    var text: String
    var remove: () -> Void

    var body: some View {
        HStack(spacing: Spacing.x8) {
            Text("\(number)")
                .font(.custom("Inter-SemiBold", size: 11, relativeTo: .caption2)).monospacedDigit()
                .foregroundStyle(DirectorColor.onAccent)
                .frame(width: 18, height: 18)
                .background(DirectorColor.amber, in: .circle)
            Text(text).directorFont(.callout).foregroundStyle(DirectorColor.textPrimary).lineLimit(1)
            Button(action: remove) {
                DirectorIcon(.x, size: 16).foregroundStyle(DirectorColor.textSecondary)
                    .frame(width: 40, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Remove \(text)")
        }
        .padding(.leading, Spacing.x12)
        .frame(minHeight: 44)
        .background(DirectorColor.bgElevated, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number), \(text)")
    }
}

struct RotateDial: View {
    var theta: Double
    var onChange: (Double) -> Void
    var onEnd: () -> Void = {}
    @State private var dragStart: Double?
    private let pointsPerDegree: CGFloat = 8

    var body: some View {
        let deg = degrees(theta)
        HStack(spacing: Spacing.x8) {
            DirectorIcon(deg < 0 ? .rotateCCW : .rotateCW, size: 20).foregroundStyle(DirectorColor.textSecondary)
            GeometryReader { geo in
                ZStack {
                    Canvas { context, size in
                        let mid = size.width / 2 - CGFloat(deg) * pointsPerDegree
                        for d in -15...15 {
                            let x = mid + CGFloat(d) * pointsPerDegree
                            guard x >= 0, x <= size.width else { continue }
                            let h: CGFloat = d % 5 == 0 ? 14 : 8
                            var path = Path()
                            path.move(to: CGPoint(x: x, y: (size.height - h) / 2))
                            path.addLine(to: CGPoint(x: x, y: (size.height + h) / 2))
                            context.stroke(path, with: .color(d == 0 ? DirectorColor.textPrimary : DirectorColor.textSecondary), lineWidth: d == 0 ? 2 : 1)
                        }
                    }
                    Capsule().fill(DirectorColor.amber).frame(width: 3, height: 24)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(height: 44)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let start = dragStart ?? deg
                        dragStart = start
                        var next = start - Double(value.translation.width / pointsPerDegree)
                        if abs(next) < 0.6 { next = 0 }
                        onChange(radians(min(15, max(-15, next))))
                    }
                    .onEnded { _ in
                        dragStart = nil
                        onEnd()
                    }
            )
            Text(label(deg)).directorFont(.callout).monospacedDigit().foregroundStyle(DirectorColor.textPrimary)
                .frame(minWidth: 40, alignment: .trailing)
        }
        .padding(.horizontal, Spacing.x12)
        .frame(minHeight: 52)
        .background(DirectorColor.bgSurface, in: .rect(cornerRadius: Radius.button, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Rotation")
        .accessibilityValue(abs(deg) < 0.5 ? "Level" : "\(Int(abs(deg).rounded())) degrees \(deg > 0 ? "right" : "left")")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(radians(min(15, deg.rounded() + 1))); onEnd()
            case .decrement: onChange(radians(max(-15, deg.rounded() - 1))); onEnd()
            @unknown default: break
            }
        }
    }

    private func label(_ deg: Double) -> String {
        let r = Int(deg.rounded())
        return r == 0 ? "0°" : (r > 0 ? "+\(r)°" : "\(r)°")
    }
}

/// Subdued hatch for unknown space outside the photograph; never generated imagery.
struct HatchPattern: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(DirectorColor.bgElevated))
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 10
            }
            context.stroke(path, with: .color(DirectorColor.border), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

private struct DimOutside: View {
    var corners: [CGPoint]
    var panel: CGSize

    var body: some View {
        Path { p in
            p.addRect(CGRect(origin: .zero, size: panel))
            p.addPath(PolygonShape(points: corners).path(in: .zero))
        }
        .fill(DirectorColor.dim, style: FillStyle(eoFill: true))
        .allowsHitTesting(false)
    }
}

private struct CornerHandles: View {
    var corners: [CGPoint]

    var body: some View {
        ForEach(0..<4, id: \.self) { i in
            Circle().fill(DirectorColor.amber)
                .frame(width: 14, height: 14)
                .overlay(Circle().stroke(DirectorColor.onAccent, lineWidth: 2))
                .position(corners[i])
                .allowsHitTesting(false)
        }
    }
}

private struct CandidateOverlay: View {
    var candidates: [PersonCandidate]
    var map: CanonicalMapping
    var select: (PersonCandidate) -> Void

    var body: some View {
        ForEach(candidates) { candidate in
            if let bounds = candidate.observation.bodyBounds {
                let a = map.point(Point2(x: bounds.minX, y: bounds.minY))
                let b = map.point(Point2(x: bounds.maxX, y: bounds.maxY))
                Button { select(candidate) } label: {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(DirectorColor.textPrimary, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                        .background(Color.white.opacity(0.001))
                }
                .frame(width: max(44, b.x - a.x), height: max(44, b.y - a.y))
                .position(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                .accessibilityLabel("Person \(candidate.id + 1)")
            }
        }
    }
}

/// Non-gesture equivalents for every frame adjustment (§7.6 accessibility).
private struct FrameAccessibility: ViewModifier {
    var draft: FrameDraft
    var controller: SessionController

    func body(content: Content) -> some View {
        let chips = draft.plan.chips.map(\.text).joined(separator: ", ")
        content
            // One focusable element so VoiceOver reaches the adjustment actions.
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.allowsDirectInteraction)
            .accessibilityActions {
                ForEach(draft.candidates) { candidate in
                    Button("Choose person \(candidate.id + 1)") { controller.selectReference(candidate) }
                }
            }
            .accessibilityLabel("Next shot frame")
            .accessibilityValue(chips.isEmpty ? "Same as this shot" : chips)
            .accessibilityAction(named: "Move left") { nudge(dx: -0.01, dy: 0) }
            .accessibilityAction(named: "Move right") { nudge(dx: 0.01, dy: 0) }
            .accessibilityAction(named: "Move up") { nudge(dx: 0, dy: -0.01) }
            .accessibilityAction(named: "Move down") { nudge(dx: 0, dy: 0.01) }
            .accessibilityAction(named: "Increase frame size") { resize(1.01) }
            .accessibilityAction(named: "Decrease frame size") { resize(0.99) }
            .accessibilityAction(named: "Rotate clockwise") { rotate(1) }
            .accessibilityAction(named: "Rotate counterclockwise") { rotate(-1) }
    }

    private func current() -> FrameDraft? { controller.draft }

    private func nudge(dx: Double, dy: Double) {
        guard let d = current() else { return }
        controller.updateDraftFrame(FrameGeometry.translated(d.frame, by: Point2(x: dx * d.size.width, y: dy * d.size.height), in: d.size))
    }

    private func resize(_ k: Double) {
        guard let d = current() else { return }
        controller.updateDraftFrame(FrameGeometry.scaled(d.frame, by: k, around: d.frame.center, in: d.size))
    }

    private func rotate(_ deg: Double) {
        guard let d = current() else { return }
        controller.updateDraftFrame(FrameGeometry.rotated(d.frame, to: d.frame.theta + radians(deg), in: d.size))
    }
}
