import SwiftUI

/// Maps image pixels onto a view rectangle: the image's four corners land exactly on the view's corners.
struct CanonicalMapping {
    var imageSize: ImageSize
    var viewSize: CGSize
    var origin: CGPoint = .zero

    var scaleX: CGFloat { viewSize.width / imageSize.width }
    var scaleY: CGFloat { viewSize.height / imageSize.height }

    func point(_ p: Point2) -> CGPoint { CGPoint(x: origin.x + p.x * scaleX, y: origin.y + p.y * scaleY) }
    func image(_ p: CGPoint) -> Point2 { Point2(x: (p.x - origin.x) / scaleX, y: (p.y - origin.y) / scaleY) }
    func imageDelta(_ d: CGSize) -> Point2 { Point2(x: d.width / scaleX, y: d.height / scaleY) }

    func corners(_ frame: FrameTransform) -> [CGPoint] {
        FrameGeometry.corners(of: frame, in: imageSize).map(point)
    }
}

struct PolygonShape: Shape {
    var points: [CGPoint]
    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard let first = points.first else { return p }
        p.move(to: first)
        points.dropFirst().forEach { p.addLine(to: $0) }
        p.closeSubpath()
        return p
    }
}

/// Outline with a 1 pt 50% black perimeter for contrast over bright photos (§4.2).
struct FrameOutline: View {
    var points: [CGPoint]
    var color: Color
    var dashed: Bool
    var lineWidth: CGFloat = 2

    var body: some View {
        ZStack {
            PolygonShape(points: points).stroke(DirectorColor.cuePerimeter, lineWidth: lineWidth + 2)
            PolygonShape(points: points).stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round, dash: dashed ? [8, 6] : []))
        }
        .allowsHitTesting(false)
    }
}

struct CueTag: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text)
            .directorFont(.tag)
            .foregroundStyle(DirectorColor.onMatched)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(color, in: .rect(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(DirectorColor.cuePerimeter, lineWidth: 1))
            .fixedSize()
            // A noninteractive tag over the photo; the frame's meaning is also in accessible text.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// Current-cue geometry over the live camera: TargetBox, AimCue or LevelCue (§14.3). One cue at a time.
struct LiveCueOverlay: View {
    var snapshot: GuidanceSnapshot
    var viewSize: CGSize
    var showTargetFrameAlways: Bool

    var body: some View {
        let map = CanonicalMapping(imageSize: snapshot.imageSize, viewSize: viewSize)
        ZStack {
            if snapshot.allMatched {
                FrameOutline(points: map.corners(.identity(for: snapshot.imageSize)).map { insetPoint($0, viewSize) }, color: DirectorColor.cueMatched, dashed: false, lineWidth: 3)
            } else if let frame = snapshot.liveFrame {
                let opacity: Double = snapshot.reliable ? 1 : 0.4
                switch snapshot.activeDimension {
                case .distance?:
                    FrameOutline(points: map.corners(frame), color: DirectorColor.cueUnmatched, dashed: true).opacity(opacity)
                case .aim?:
                    if showTargetFrameAlways { FrameOutline(points: map.corners(frame), color: DirectorColor.cueUnmatched, dashed: true).opacity(0.5) }
                    if let direction = snapshot.aimDirection {
                        AimArrow(direction: direction, magnitude: snapshot.reliable ? abs(snapshot.statuses.first { $0.dimension == .aim }?.error ?? 0) : 0)
                            .position(x: viewSize.width / 2, y: viewSize.height / 2)
                            .opacity(opacity)
                    }
                case .rotate?:
                    if showTargetFrameAlways { FrameOutline(points: map.corners(frame), color: DirectorColor.cueUnmatched, dashed: true).opacity(0.5) }
                    if let residual = snapshot.rotateDegrees {
                        LevelCue(residualDegrees: residual, width: viewSize.width * 0.7)
                            .position(x: viewSize.width / 2, y: viewSize.height / 2)
                            .opacity(opacity)
                    }
                case nil:
                    EmptyView()
                }
            }
        }
        .frame(width: viewSize.width, height: viewSize.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func insetPoint(_ p: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: min(max(p.x, 2), size.width - 2), y: min(max(p.y, 2), size.height - 2))
    }
}

struct AimArrow: View {
    var direction: AimDirection
    var magnitude: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let angle: Double = switch direction {
        case .up: 0
        case .right: 90
        case .down: 180
        case .left: 270
        }
        ZStack {
            Circle().fill(DirectorColor.cuePerimeter).frame(width: 72, height: 72)
            DirectorIcon(.arrowUp, size: 44).foregroundStyle(DirectorColor.cueUnmatched)
                .rotationEffect(.degrees(angle))
        }
        .opacity(max(0.45, min(1, magnitude * 10)))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: direction)
    }
}

struct LevelCue: View {
    var residualDegrees: Double
    var width: CGFloat

    var body: some View {
        let matched = abs(residualDegrees) <= 1
        ZStack {
            line(color: .white).overlay(alignment: .leading) {
                Text("You").directorFont(.tag).foregroundStyle(.white).offset(y: -14)
            }
            if !matched {
                line(color: DirectorColor.cueUnmatched)
                    // Same clockwise convention as the frame outline: positive residual tilts clockwise.
                    .rotationEffect(.degrees(residualDegrees))
                    .overlay(alignment: .trailing) {
                        Text("Target").directorFont(.tag).foregroundStyle(DirectorColor.cueUnmatched).offset(y: 14)
                    }
            }
        }
        .frame(width: width, height: 60)
    }

    private func line(color: Color) -> some View {
        Capsule().fill(color).frame(width: width, height: 3)
            .overlay(Capsule().stroke(DirectorColor.cuePerimeter, lineWidth: 1))
    }
}

extension GuidanceSnapshot {
    var bannerIcon: DirectorIconName {
        if allMatched { return .circleCheck }
        guard reliable else { return .hand }
        switch activeDimension {
        case .distance: return .footprints
        case .aim:
            switch aimDirection {
            case .down: return .arrowDown
            case .left: return .arrowLeft
            case .right: return .arrowRight
            default: return .arrowUp
            }
        case .rotate: return (rotateDegrees ?? 0) >= 0 ? .rotateCW : .rotateCCW
        case nil: return .hand
        }
    }
}
