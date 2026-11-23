#if DIRECTOR_DEMO
import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Simulated Photographer pose for the synthetic demo camera.
struct DemoCameraPose: Sendable, Equatable {
    /// Magnification relative to the scene's reference framing.
    var k: Double = 1
    /// Image-space translation in canonical (750×1000) pixels.
    var shift = Point2.zero
    /// Physical clockwise roll of the simulated phone, radians.
    var roll: Double = 0
}

/// Clearly labeled synthetic rooftop scene used only by demo/test builds (§17.3).
enum DemoArt {
    static let canonical = ImageSize.reference
    /// Scene-space subject (Jess) in the 750×1000 reference: torso anchor and torso length.
    static let sceneAnchor = Point2(x: 300, y: 560)
    static let sceneTorso: Double = 150

    static func transform(_ p: Point2, pose: DemoCameraPose) -> Point2 {
        let o = canonical.center
        return o + (p - o).rotated(by: -pose.roll) * pose.k + pose.shift
    }

    /// Analytic person observation for a pose, normalized coordinates (stands in for Vision in demo).
    /// Shoulder midpoint in scene space; this is what the live measurement tracks.
    static var shoulderMid: Point2 { sceneAnchor - Point2(x: 0, y: sceneTorso / 2) }

    static func person(for pose: DemoCameraPose) -> PersonPose {
        let neckScene = shoulderMid
        let head = transform(neckScene - Point2(x: 0, y: 45), pose: pose)
        let left = transform(shoulderMid - Point2(x: 50, y: 0), pose: pose)
        let right = transform(shoulderMid + Point2(x: 50, y: 0), pose: pose)
        let corners = [Point2(x: sceneAnchor.x - 70, y: sceneAnchor.y - 170), Point2(x: sceneAnchor.x + 70, y: sceneAnchor.y - 170),
                       Point2(x: sceneAnchor.x + 70, y: sceneAnchor.y + 260), Point2(x: sceneAnchor.x - 70, y: sceneAnchor.y + 260)]
            .map { transform($0, pose: pose) }
        let n = { (p: Point2) in canonical.normalized(p) }
        let bounds = Rect2(minX: corners.map(\.x).min()! / canonical.width, minY: corners.map(\.y).min()! / canonical.height,
                           maxX: corners.map(\.x).max()! / canonical.width, maxY: corners.map(\.y).max()! / canonical.height)
        return PersonPose(leftShoulder: n(left), rightShoulder: n(right), head: n(head), bounds: bounds, quality: 0.9)
    }

    static func render(pose: DemoCameraPose, width: Int, hue: Double = 0.08, label: Bool = true) -> CGImage? {
        let height = width * 4 / 3
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let s = Double(width) / canonical.width
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: CGFloat(s), y: -CGFloat(s))
        // Camera transform: scene → image.
        let o = canonical.center
        ctx.translateBy(x: o.x + pose.shift.x, y: o.y + pose.shift.y)
        ctx.scaleBy(x: pose.k, y: pose.k)
        ctx.rotate(by: -pose.roll)
        ctx.translateBy(x: -o.x, y: -o.y)

        let sky = UIColor(hue: hue, saturation: 0.55, brightness: 0.98, alpha: 1).cgColor
        let low = UIColor(hue: hue + 0.03, saturation: 0.75, brightness: 0.75, alpha: 1).cgColor
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [sky, low] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: -1500), end: CGPoint(x: 0, y: 700), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        // Sun
        ctx.setFillColor(UIColor(white: 1, alpha: 0.85).cgColor)
        ctx.fillEllipse(in: CGRect(x: 520, y: 330, width: 90, height: 90))
        // Skyline
        ctx.setFillColor(UIColor(hue: 0.62, saturation: 0.35, brightness: 0.22, alpha: 1).cgColor)
        var x = -900.0
        var i = 0
        while x < 1700 {
            let w = 60.0 + Double((i * 37) % 70)
            let h = 120.0 + Double((i * 53) % 220)
            ctx.fill(CGRect(x: x, y: 640 - h, width: w, height: h + 2000))
            x += w + 6
            i += 1
        }
        // Rooftop ledge
        ctx.setFillColor(UIColor(white: 0.12, alpha: 1).cgColor)
        ctx.fill(CGRect(x: -1500, y: 640, width: 4000, height: 2500))
        ctx.setFillColor(UIColor(white: 0.3, alpha: 1).cgColor)
        ctx.fill(CGRect(x: -1500, y: 636, width: 4000, height: 8))

        // Jess (stylized figure)
        let a = sceneAnchor
        ctx.setFillColor(UIColor(red: 0.95, green: 0.78, blue: 0.62, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: a.x - 30, y: a.y - sceneTorso / 2 - 95, width: 60, height: 70))
        ctx.setFillColor(UIColor(red: 0.2, green: 0.12, blue: 0.08, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: a.x - 34, y: a.y - sceneTorso / 2 - 104, width: 68, height: 44))
        ctx.setFillColor(UIColor(red: 0.85, green: 0.25, blue: 0.3, alpha: 1).cgColor)
        let torso = UIBezierPath(roundedRect: CGRect(x: a.x - 55, y: a.y - sceneTorso / 2 - 8, width: 110, height: sceneTorso + 30), cornerRadius: 30)
        ctx.addPath(torso.cgPath)
        ctx.fillPath()
        ctx.setFillColor(UIColor(red: 0.15, green: 0.18, blue: 0.3, alpha: 1).cgColor)
        ctx.fill(CGRect(x: a.x - 48, y: a.y + sceneTorso / 2 + 10, width: 40, height: 230))
        ctx.fill(CGRect(x: a.x + 8, y: a.y + sceneTorso / 2 + 10, width: 40, height: 230))

        if label {
            ctx.resetClip()
            let image = ctx.makeImage()
            return image.flatMap { addLabel(to: $0) }
        }
        return ctx.makeImage()
    }

    private static func addLabel(to image: CGImage) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let renderer = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
        let result = renderer.image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
            let text = "SYNTHETIC DEMO SCENE" as NSString
            let font = UIFont.systemFont(ofSize: size.width * 0.028, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white.withAlphaComponent(0.8)]
            text.draw(at: CGPoint(x: size.width * 0.03, y: size.height - size.width * 0.06), withAttributes: attrs)
        }
        return result.cgImage
    }

    static func jpeg(pose: DemoCameraPose, width: Int, quality: Double = 0.8, hue: Double = 0.08) -> Data? {
        guard let image = render(pose: pose, width: width, hue: hue) else { return nil }
        return ImageTools.jpeg(image, quality: quality)
    }
}
#endif
