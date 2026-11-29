import SwiftUI

enum LinkQuality: Equatable {
    case connected, slow, reconnecting, unreachable

    var text: String {
        switch self {
        case .connected: "Connected"
        case .slow: "Connection slow"
        case .reconnecting: "Reconnecting…"
        case .unreachable: "Can't reach your partner"
        }
    }
}

struct SessionBar: View {
    var partnerName: String
    var quality: LinkQuality
    var isDemo = false
    var flash: FlashControl?
    var onEnd: () -> Void

    struct FlashControl {
        var isOn: Bool
        var isEnabled: Bool
        var disabledReason: String?
        var toggle: () -> Void
    }

    var body: some View {
        HStack(spacing: Spacing.x8) {
            DirectorIcon(quality == .connected ? .wifi : .wifiOff, size: 20)
                .foregroundStyle(quality == .connected ? DirectorColor.textSecondary : DirectorColor.amber)
            VStack(alignment: .leading, spacing: 0) {
                Text(partnerName).directorFont(.callout).foregroundStyle(DirectorColor.textPrimary).lineLimit(1)
                Text(isDemo ? "\(quality.text) · Demo" : quality.text).directorFont(.caption).foregroundStyle(DirectorColor.textSecondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(partnerName), \(quality.text)\(isDemo ? ", demo session" : "")")
            Spacer(minLength: Spacing.x8)
            if let flash {
                // Stays tappable when unavailable so the tap can explain why.
                IconButton(icon: flash.isOn ? .zap : .zapOff, label: flash.isOn ? "Flash on" : "Flash off",
                           tint: flash.isOn ? DirectorColor.amber : DirectorColor.textPrimary, action: flash.toggle)
                    .opacity(flash.isEnabled ? 1 : 0.45)
                    .accessibilityHint(flash.disabledReason ?? "Toggles the still-photo flash")
            }
            Button("End", action: onEnd)
                .buttonStyle(.directorText)
                .accessibilityLabel("End session")
        }
        .padding(.horizontal, Spacing.x16)
        .frame(minHeight: 52)
    }
}

struct ShutterButton: View {
    enum Mode { case ready, matched, disabled }
    var mode: Mode
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(mode == .matched ? DirectorColor.cueMatched : Color.white, lineWidth: 4)
                    .frame(width: 72, height: 72)
                Circle().fill(mode == .disabled ? Color.white.opacity(0.35) : Color.white)
                    .frame(width: 58, height: 58)
                if mode == .matched {
                    DirectorIcon(.check, size: 24).foregroundStyle(DirectorColor.onMatched)
                }
            }
            .frame(width: 80, height: 80)
            .contentShape(.circle)
        }
        .buttonStyle(ShutterPressStyle(reduceMotion: reduceMotion))
        .disabled(mode == .disabled)
        .accessibilityLabel(mode == .matched ? "Take photo, matched" : "Take photo")
    }
}

private struct ShutterPressStyle: ButtonStyle {
    var reduceMotion: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.9 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct CameraThumbnail: View {
    var image: UIImage?
    var count: Int
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    DirectorIcon(.image, size: 20).foregroundStyle(DirectorColor.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(DirectorColor.bgElevated)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(.rect(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
            .frame(width: 52, height: 52)
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Open kept photos")
        .accessibilityValue(count == 1 ? "1 photo" : "\(count) photos")
    }
}

/// Progress generated from the actual requested cue list.
struct ProgressSteps: View {
    var dimensions: [CueDimension]
    var completed: [CueDimension]
    var active: CueDimension?
    var allMatched: Bool

    var body: some View {
        HStack(spacing: 6) {
            ForEach(dimensions, id: \.self) { dim in
                ZStack {
                    if completed.contains(dim) || allMatched {
                        Circle().fill(DirectorColor.cueMatched).frame(width: 14, height: 14)
                        DirectorIcon(.check, size: 10).foregroundStyle(DirectorColor.onMatched)
                    } else if dim == active {
                        Circle().fill(DirectorColor.cueUnmatched).frame(width: 10, height: 10)
                    } else {
                        Circle().strokeBorder(DirectorColor.textSecondary, lineWidth: 1.5).frame(width: 10, height: 10)
                    }
                }
                .frame(width: 14, height: 14)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        if allMatched { return "All \(dimensions.count) steps matched" }
        let idx = active.flatMap { dimensions.firstIndex(of: $0) }.map { $0 + 1 } ?? dimensions.count
        return "Step \(idx) of \(dimensions.count)"
    }
}

/// Live-camera banner on a controlled dark material for predictable contrast.
struct CueBanner: View {
    var icon: DirectorIconName
    var text: String
    var tone: Tone
    var dimensions: [CueDimension]
    var completed: [CueDimension]
    var active: CueDimension?
    var allMatched: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    enum Tone { case unmatched, matched, neutral }

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) {
                DirectorIcon(icon, size: 24)
                    .foregroundStyle(iconColor)
                Text(text).directorFont(.callout).foregroundStyle(DirectorColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if !dimensions.isEmpty {
                ProgressSteps(dimensions: dimensions, completed: completed, active: active, allMatched: allMatched)
            }
        }
        .padding(.horizontal, Spacing.x16)
        .padding(.vertical, Spacing.x12)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .background(BannerMaterial(), in: .rect(cornerRadius: Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(borderColor, lineWidth: tone == .neutral ? 0 : 1.5))
        .accessibilityElement(children: .combine)
    }

    private var iconColor: Color {
        switch tone {
        case .unmatched: DirectorColor.cueUnmatched
        case .matched: DirectorColor.cueMatched
        case .neutral: DirectorColor.textPrimary
        }
    }

    private var borderColor: Color {
        switch tone {
        case .unmatched: DirectorColor.cueUnmatched.opacity(0.6)
        case .matched: DirectorColor.cueMatched
        case .neutral: .clear
        }
    }
}

/// #1C1C1E at 72% over native blur; opaque surface under Reduce Transparency.
struct BannerMaterial: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
        if environment.accessibilityReduceTransparency {
            return AnyShapeStyle(DirectorColor.bgSurface)
        }
        return AnyShapeStyle(DirectorColor.bgSurface.opacity(0.72))
    }
}

struct SubjectStatusPill: View {
    var text: String
    var dimensions: [CueDimension] = []
    var completed: [CueDimension] = []
    var active: CueDimension?
    var matched: Bool = false

    var body: some View {
        HStack(spacing: Spacing.x8) {
            if matched {
                ZStack {
                    Circle().fill(DirectorColor.cueMatched).frame(width: 20, height: 20)
                    DirectorIcon(.check, size: 14).foregroundStyle(DirectorColor.onMatched)
                }
            }
            Text(text).directorFont(.callout).foregroundStyle(DirectorColor.textPrimary)
                .lineLimit(2).minimumScaleFactor(0.9)
            if !dimensions.isEmpty && !matched {
                ProgressSteps(dimensions: dimensions, completed: completed, active: active, allMatched: false)
            }
        }
        .padding(.horizontal, Spacing.x16)
        .frame(minHeight: matched ? 52 : 52)
        .background(BannerMaterial(), in: .capsule)
        .overlay(Capsule().strokeBorder(matched ? DirectorColor.cueMatched : .clear, lineWidth: 1.5))
        .accessibilityElement(children: .combine)
    }
}

struct ToastBanner: View {
    var icon: DirectorIconName
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: Spacing.x12) {
            DirectorIcon(icon, size: 20).foregroundStyle(DirectorColor.textPrimary)
            Text(message).directorFont(.callout).foregroundStyle(DirectorColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.directorText)
            }
        }
        .padding(.leading, Spacing.x16)
        .padding(.trailing, actionTitle == nil ? Spacing.x16 : Spacing.x4)
        .padding(.vertical, Spacing.x8)
        .frame(minHeight: 52)
        .background(DirectorColor.bgSurface, in: .rect(cornerRadius: Radius.card, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 8)
        .accessibilityElement(children: .contain)
    }
}
