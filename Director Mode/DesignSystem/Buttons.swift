import SwiftUI

enum DirectorButtonKind { case primary, secondary, text }

struct DirectorButtonStyle: ButtonStyle {
    var kind: DirectorButtonKind = .primary
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .directorFont(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(foreground)
            .frame(maxWidth: kind == .text ? nil : .infinity, minHeight: kind == .text ? 44 : 52)
            .padding(.horizontal, kind == .text ? Spacing.x8 : Spacing.x16)
            .background(background(pressed: configuration.isPressed), in: .rect(cornerRadius: Radius.button, style: .continuous))
            .contentShape(.rect(cornerRadius: Radius.button, style: .continuous))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var foreground: Color {
        guard isEnabled else { return DirectorColor.textSecondary }
        switch kind {
        case .primary: return DirectorColor.onAccent
        case .secondary: return DirectorColor.textPrimary
        case .text: return DirectorColor.amber
        }
    }

    private func background(pressed: Bool) -> Color {
        switch kind {
        case .primary:
            guard isEnabled else { return DirectorColor.bgElevated }
            return pressed ? DirectorColor.amberPressed : DirectorColor.amber
        case .secondary:
            return pressed ? DirectorColor.bgPressed : DirectorColor.bgElevated
        case .text:
            return pressed ? DirectorColor.bgPressed.opacity(0.6) : .clear
        }
    }
}

extension ButtonStyle where Self == DirectorButtonStyle {
    static var directorPrimary: DirectorButtonStyle { DirectorButtonStyle(kind: .primary) }
    static var directorSecondary: DirectorButtonStyle { DirectorButtonStyle(kind: .secondary) }
    static var directorText: DirectorButtonStyle { DirectorButtonStyle(kind: .text) }
}

/// 44×44 minimum target around a smaller visible icon.
struct IconButton: View {
    var icon: DirectorIconName
    var label: String
    var size: CGFloat = 24
    var background: Bool = false
    var tint: Color = DirectorColor.textPrimary
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            DirectorIcon(icon, size: size)
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(background ? DirectorColor.bgElevated : .clear, in: .circle)
                .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}

/// Neutral press feedback for custom-drawn buttons.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!isEnabled ? 0.4 : (configuration.isPressed ? 0.75 : 1))
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct ActionCard: View {
    var icon: DirectorIconName
    var title: String
    var subtitle: String
    var prominent: Bool
    var action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.x8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: Spacing.x12))
        Button(action: action) {
            layout {
                DirectorIcon(icon, size: 24)
                    .frame(width: 44, height: 44)
                    .background(prominent ? DirectorColor.onAccent.opacity(0.12) : DirectorColor.bgElevated, in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).directorFont(.headline)
                    Text(subtitle).directorFont(.caption)
                        .foregroundStyle(prominent ? DirectorColor.onAccent.opacity(0.8) : DirectorColor.textSecondary)
                }
                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 0)
                    DirectorIcon(.chevronRight, size: 20).opacity(0.7)
                }
            }
            .foregroundStyle(prominent ? DirectorColor.onAccent : DirectorColor.textPrimary)
            .padding(Spacing.x16)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .background(prominent ? DirectorColor.amber : DirectorColor.bgSurface, in: .rect(cornerRadius: Radius.card, style: .continuous))
            .contentShape(.rect(cornerRadius: Radius.card, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(subtitle)")
        .accessibilityAddTraits(.isButton)
    }
}

struct InitialsAvatar: View {
    var name: String
    var size: CGFloat = 44

    var body: some View {
        Text(SessionCopy.initials(for: name))
            .font(.custom("Inter-SemiBold", size: size * 0.36, relativeTo: .callout))
            .foregroundStyle(DirectorColor.textPrimary)
            .frame(width: size, height: size)
            .background(DirectorColor.bgElevated, in: .circle)
            .accessibilityHidden(true)
    }
}

struct SectionHeader: View {
    var title: String
    var body: some View {
        Text(title)
            .directorFont(.callout)
            .foregroundStyle(DirectorColor.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
