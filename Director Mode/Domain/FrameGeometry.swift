import Foundation

struct Point2: Codable, Sendable, Equatable, Hashable {
    var x: Double
    var y: Double

    static let zero = Point2(x: 0, y: 0)

    static func + (a: Point2, b: Point2) -> Point2 { Point2(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: Point2, b: Point2) -> Point2 { Point2(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: Point2, k: Double) -> Point2 { Point2(x: a.x * k, y: a.y * k) }
    static func / (a: Point2, k: Double) -> Point2 { Point2(x: a.x / k, y: a.y / k) }

    func dot(_ other: Point2) -> Double { x * other.x + y * other.y }
    var length: Double { (x * x + y * y).squareRoot() }
    var isFinite: Bool { x.isFinite && y.isFinite }

    /// R(θ) = [[cosθ, −sinθ], [sinθ, cosθ]]; positive θ is clockwise in y-down image space.
    func rotated(by theta: Double) -> Point2 {
        let c = cos(theta), s = sin(theta)
        return Point2(x: c * x - s * y, y: s * x + c * y)
    }
}

struct Rect2: Codable, Sendable, Equatable, Hashable {
    var minX: Double
    var minY: Double
    var maxX: Double
    var maxY: Double

    var width: Double { maxX - minX }
    var height: Double { maxY - minY }
    var center: Point2 { Point2(x: (minX + maxX) / 2, y: (minY + maxY) / 2) }
}

struct ImageSize: Codable, Sendable, Equatable, Hashable {
    var width: Double
    var height: Double

    /// Canonical portrait 3:4 aperture used by the reference fixture.
    static let reference = ImageSize(width: 750, height: 1000)

    var center: Point2 { Point2(x: width / 2, y: height / 2) }

    var corners: [Point2] {
        [Point2(x: 0, y: 0), Point2(x: width, y: 0), Point2(x: width, y: height), Point2(x: 0, y: height)]
    }

    func normalized(_ p: Point2) -> Point2 { Point2(x: p.x / width, y: p.y / height) }
    func pixels(_ uv: Point2) -> Point2 { Point2(x: uv.x * width, y: uv.y * height) }
}

/// Requested next-shot frame over a reference image: center C (pixels), uniform scale s and clockwise θ.
struct FrameTransform: Codable, Sendable, Equatable, Hashable {
    var center: Point2
    var scale: Double
    var theta: Double

    static func identity(for size: ImageSize) -> FrameTransform {
        FrameTransform(center: size.center, scale: 1, theta: 0)
    }

    var isFinite: Bool { center.isFinite && scale.isFinite && theta.isFinite && scale > 0 }
}

func degrees(_ radians: Double) -> Double { radians * 180 / .pi }
func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }

/// Wrap an angle to (−π, π].
func wrapAngle(_ a: Double) -> Double {
    var r = a.truncatingRemainder(dividingBy: 2 * .pi)
    if r <= -.pi { r += 2 * .pi }
    if r > .pi { r -= 2 * .pi }
    return r
}

struct EditorBounds: Sendable, Equatable {
    var minScale = 0.50
    var maxScale = 1.25
    var maxTheta = radians(15)
    /// Corners must stay inside [−margin, 1 + margin] of each image dimension.
    var margin = 0.20

    static let standard = EditorBounds()
}

struct Deadbands: Sendable, Equatable {
    var scale = 0.03
    var placement = 0.02
    var rotation = radians(1)

    static let standard = Deadbands()
}

enum FrameGeometry {
    /// qᵢ = C + s·R(θ)·(vᵢ − O), clockwise from the original top-left corner.
    static func corners(of frame: FrameTransform, in size: ImageSize) -> [Point2] {
        let o = size.center
        return size.corners.map { v in frame.center + (v - o).rotated(by: frame.theta) * frame.scale }
    }

    /// F(p) = O + R(−θ)·(p − C)/s: where reference point p should appear in the next image.
    static func map(_ p: Point2, through frame: FrameTransform, in size: ImageSize) -> Point2 {
        size.center + ((p - frame.center) / frame.scale).rotated(by: -frame.theta)
    }

    /// Inverse of `map`: the reference-image point that lands at next-image point q.
    static func unmap(_ q: Point2, through frame: FrameTransform, in size: ImageSize) -> Point2 {
        frame.center + (q - size.center).rotated(by: frame.theta) * frame.scale
    }

    static func targetAnchor(for anchor: Point2, frame: FrameTransform, in size: ImageSize) -> Point2 {
        map(anchor, through: frame, in: size)
    }

    /// C = A₀ − s·R(θ)·(A − O): the frame center that places reference anchor A₀ at next-image point A.
    static func solveCenter(referenceAnchor a0: Point2, desiredAnchor a: Point2, scale: Double, theta: Double, in size: ImageSize) -> Point2 {
        a0 - (a - size.center).rotated(by: theta) * scale
    }

    static func isWithinBounds(_ frame: FrameTransform, in size: ImageSize, bounds: EditorBounds = .standard, epsilon: Double = 1e-9) -> Bool {
        guard frame.isFinite else { return false }
        guard frame.scale >= bounds.minScale - epsilon, frame.scale <= bounds.maxScale + epsilon else { return false }
        guard abs(frame.theta) <= bounds.maxTheta + epsilon else { return false }
        let minX = -bounds.margin * size.width, maxX = (1 + bounds.margin) * size.width
        let minY = -bounds.margin * size.height, maxY = (1 + bounds.margin) * size.height
        return corners(of: frame, in: size).allSatisfy {
            $0.x >= minX - epsilon && $0.x <= maxX + epsilon && $0.y >= minY - epsilon && $0.y <= maxY + epsilon
        }
    }

    /// Nearest valid transform: clamp scale and angle, then translate into the workspace,
    /// shrinking only when the rotated frame cannot fit at its current size.
    static func clamped(_ frame: FrameTransform, in size: ImageSize, bounds: EditorBounds = .standard) -> FrameTransform {
        var f = frame
        if !f.center.isFinite { f.center = size.center }
        if !f.scale.isFinite || f.scale <= 0 { f.scale = 1 }
        if !f.theta.isFinite { f.theta = 0 }
        f.scale = min(max(f.scale, bounds.minScale), bounds.maxScale)
        f.theta = min(max(f.theta, -bounds.maxTheta), bounds.maxTheta)

        let minX = -bounds.margin * size.width, maxX = (1 + bounds.margin) * size.width
        let minY = -bounds.margin * size.height, maxY = (1 + bounds.margin) * size.height
        // Largest scale whose rotated bounding box fits the workspace (exact, not stepwise).
        let c = abs(cos(f.theta)), s = abs(sin(f.theta))
        let fitScale = min((maxX - minX) / (size.width * c + size.height * s),
                           (maxY - minY) / (size.width * s + size.height * c))
        f.scale = max(bounds.minScale, min(f.scale, fitScale))
        let pts = corners(of: f, in: size)
        let lo = Point2(x: pts.map(\.x).min()!, y: pts.map(\.y).min()!)
        let hi = Point2(x: pts.map(\.x).max()!, y: pts.map(\.y).max()!)
        var dx = 0.0, dy = 0.0
        if lo.x < minX { dx = minX - lo.x } else if hi.x > maxX { dx = maxX - hi.x }
        if lo.y < minY { dy = minY - lo.y } else if hi.y > maxY { dy = maxY - hi.y }
        f.center = f.center + Point2(x: dx, y: dy)
        return f
    }

    // MARK: Gesture helpers (start snapshot + cumulative delta)

    static func translated(_ start: FrameTransform, by delta: Point2, in size: ImageSize, bounds: EditorBounds = .standard) -> FrameTransform {
        var f = start
        f.center = start.center + delta
        return clamped(f, in: size, bounds: bounds)
    }

    /// Resize uniformly around the corner opposite `cornerIndex`, projecting the drag on the start diagonal.
    static func resized(_ start: FrameTransform, cornerIndex: Int, dragTo point: Point2, in size: ImageSize, bounds: EditorBounds = .standard) -> FrameTransform {
        let pts = corners(of: start, in: size)
        let dragged = pts[cornerIndex % 4]
        let opposite = pts[(cornerIndex + 2) % 4]
        let diagonal = dragged - opposite
        let lengthSquared = diagonal.dot(diagonal)
        guard lengthSquared > 0 else { return start }
        var ratio = (point - opposite).dot(diagonal) / lengthSquared
        let minRatio = bounds.minScale / start.scale, maxRatio = bounds.maxScale / start.scale
        ratio = min(max(ratio, minRatio), maxRatio)
        var f = start
        f.scale = start.scale * ratio
        f.center = opposite + diagonal * (ratio / 2)
        return clamped(f, in: size, bounds: bounds)
    }

    /// Pinch around an image-space centroid.
    static func scaled(_ start: FrameTransform, by magnification: Double, around anchor: Point2, in size: ImageSize, bounds: EditorBounds = .standard) -> FrameTransform {
        guard magnification.isFinite, magnification > 0 else { return start }
        let newScale = min(max(start.scale * magnification, bounds.minScale), bounds.maxScale)
        let k = newScale / start.scale
        var f = start
        f.scale = newScale
        f.center = anchor + (start.center - anchor) * k
        return clamped(f, in: size, bounds: bounds)
    }

    /// Rotation changes θ only (§13.2). If the full angle cannot fit at the current scale, rotate as far as
    /// it fits instead of shrinking the frame.
    static func rotated(_ start: FrameTransform, to theta: Double, in size: ImageSize, bounds: EditorBounds = .standard) -> FrameTransform {
        let target = min(max(theta, -bounds.maxTheta), bounds.maxTheta)
        // An angle "fits" only if the frame stays in bounds with its centre and scale unchanged.
        func fitting(_ t: Double) -> FrameTransform? {
            var f = start
            f.theta = t
            return isWithinBounds(f, in: size, bounds: bounds) ? f : nil
        }
        if let f = fitting(target) { return f }
        guard fitting(start.theta) != nil else { var f = start; f.theta = target; return clamped(f, in: size, bounds: bounds) }
        var lo = start.theta, hi = target
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if fitting(mid) != nil { lo = mid } else { hi = mid }
        }
        return fitting(lo) ?? start
    }
}
