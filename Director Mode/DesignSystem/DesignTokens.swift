import CoreText
import SwiftUI

/// Named app colors from the A5 style guide (§4.2). Never substitute `.orange` / `.green`.
enum DirectorColor {
    static let bgApp = Color("BgApp")
    static let bgSurface = Color("BgSurface")
    static let bgElevated = Color("BgElevated")
    static let bgPressed = Color("BgPressed")
    static let border = Color("BorderDefault")
    static let textPrimary = Color("TextPrimary")
    static let textSecondary = Color("TextSecondary")
    static let textDisabled = Color("TextDisabled")
    static let amber = Color("AccentAmber")
    static let amberHover = Color("AmberHover")
    static let amberPressed = Color("AmberPressed")
    static let amberTint = Color("AmberTint")
    static let onAccent = Color("OnAccent")
    static let cueUnmatched = Color("CueUnmatched")
    static let cueMatched = Color("CueMatched")
    static let onMatched = Color("OnMatched")
    static let presentationBg = Color("PresentationBg")
    static let dim = Color.black.opacity(0.55)
    static let scrim = Color.black.opacity(0.5)
    /// 50% black perimeter around cue graphics over photos (3.98:1 against white sky).
    static let cuePerimeter = Color.black.opacity(0.5)
}

enum Spacing {
    static let x4: CGFloat = 4
    static let x8: CGFloat = 8
    static let x12: CGFloat = 12
    static let x16: CGFloat = 16
    static let x20: CGFloat = 20
    static let x24: CGFloat = 24
    static let x32: CGFloat = 32
    static let inset: CGFloat = 20
}

enum Radius {
    static let button: CGFloat = 14
    static let card: CGFloat = 16
    static let photo: CGFloat = 12
    static let sheet: CGFloat = 24
}

enum TypeToken {
    case largeTitle, title, headline, body, callout, caption, tag, presentationLabel

    var postScriptName: String {
        switch self {
        case .largeTitle: "Inter-Bold"
        case .title, .headline, .tag, .presentationLabel: "Inter-SemiBold"
        case .body, .caption: "Inter-Regular"
        case .callout: "Inter-Medium"
        }
    }

    var size: CGFloat {
        switch self {
        case .largeTitle: 34
        case .title: 28
        case .headline, .body: 17
        case .callout, .presentationLabel: 15
        case .caption: 13
        case .tag: 11
        }
    }

    var relativeTo: Font.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title
        case .headline: .headline
        case .body: .body
        case .callout, .presentationLabel: .callout
        case .caption: .caption
        case .tag: .caption2
        }
    }

    var font: Font { .custom(postScriptName, size: size, relativeTo: relativeTo) }
}

extension View {
    func directorFont(_ token: TypeToken) -> some View {
        font(token.font).tracking(token == .tag ? 0.4 : 0)
    }
}

enum DirectorFonts {
    /// Registers the bundled Inter faces wherever the build system placed them in the bundle.
    static func register() {
        guard let root = Bundle.main.resourceURL,
              let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "ttf" && url.lastPathComponent.hasPrefix("Inter-") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

/// Lucide icons bundled as template vectors (ISC license).
enum DirectorIconName: String {
    case house, history, settings, zap, zapOff = "zap-off", x, check, trash = "trash-2", chevronLeft = "chevron-left"
    case chevronRight = "chevron-right", share, download, qrCode = "qr-code", scanLine = "scan-line", signal
    case arrowUp = "arrow-up", arrowDown = "arrow-down", arrowLeft = "arrow-left", arrowRight = "arrow-right"
    case footprints, rotateCW = "rotate-cw", rotateCCW = "rotate-ccw", wand = "wand-sparkles", circleCheck = "circle-check"
    case undo = "undo-2", wifi, wifiOff = "wifi-off", camera, image, alert = "triangle-alert", info, refresh = "refresh-cw"
    case user, users, plus, minus, circleAlert = "circle-alert", loader = "loader-circle", lock, scanFace = "scan-face"
    case hand, sparkles, move
}

struct DirectorIcon: View {
    var name: DirectorIconName
    var size: CGFloat = 24

    init(_ name: DirectorIconName, size: CGFloat = 24) {
        self.name = name
        self.size = size
    }

    var body: some View {
        Image("icon-\(name.rawValue)")
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
