import AVFoundation
import CoreImage
import ImageIO
import Synchronization
import UniformTypeIdentifiers
import Vision

/// One detected person, normalized top-left image coordinates.
///
/// Measured from the shoulders: on real photos Vision rates the neck and shoulders at 0.4–0.8 confidence
/// while the hip center is often 0.3 or less and disappears once the person fills the frame.
struct PersonPose: Sendable, Equatable {
    var leftShoulder: Point2
    var rightShoulder: Point2
    var head: Point2?
    var bounds: Rect2
    var quality: Double

    func observation(in size: ImageSize) -> SubjectObservation {
        let l = size.pixels(leftShoulder), r = size.pixels(rightShoulder)
        return SubjectObservation(
            anchor: (l + r) / 2,
            size: (l - r).length,
            head: head.map { size.pixels($0) },
            bodyBounds: Rect2(minX: bounds.minX * size.width, minY: bounds.minY * size.height,
                              maxX: bounds.maxX * size.width, maxY: bounds.maxY * size.height),
            quality: quality
        )
    }
}

struct PoseSample: Sendable {
    /// Monotonic seconds of the source frame.
    var time: Double
    var persons: [PersonPose]
    var imageWidth: Int = 0
    var imageHeight: Int = 0
    /// Device roll read when the frame was processed, before Vision ran.
    var roll: RollSample?
}

enum PoseDetector {
    static let minimumJointConfidence: Float = 0.2

    /// Live frames: orientation comes from the buffer's shape so a landscape (unrotated) buffer is still read upright.
    static func detect(pixelBuffer: CVPixelBuffer) -> [PersonPose] {
        let landscape = CVPixelBufferGetWidth(pixelBuffer) > CVPixelBufferGetHeight(pixelBuffer)
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: landscape ? .right : .up)
        return run(handler)
    }

    static func detect(cgImage: CGImage) -> [PersonPose] {
        run(VNImageRequestHandler(cgImage: cgImage, orientation: .up))
    }

    private static func run(_ handler: VNImageRequestHandler) -> [PersonPose] {
        let request = VNDetectHumanBodyPoseRequest()
        do { try handler.perform([request]) } catch { return [] }
        return (request.results ?? []).compactMap(pose(from:))
    }

    private static func pose(from observation: VNHumanBodyPoseObservation) -> PersonPose? {
        guard let points = try? observation.recognizedPoints(.all) else { return nil }
        func pt(_ name: VNHumanBodyPoseObservation.JointName) -> (Point2, Float)? {
            guard let p = points[name], p.confidence >= minimumJointConfidence else { return nil }
            // Vision is lower-left normalized; canonical space is top-left.
            return (Point2(x: Double(p.location.x), y: 1 - Double(p.location.y)), p.confidence)
        }
        guard let left = pt(.leftShoulder), let right = pt(.rightShoulder) else { return nil }
        let headCandidates = [pt(.nose), pt(.leftEye), pt(.rightEye)].compactMap { $0?.0 }
        let head = headCandidates.isEmpty ? nil : headCandidates.reduce(Point2.zero, +) / Double(headCandidates.count)
        let all = points.values.filter { $0.confidence >= minimumJointConfidence }
            .map { Point2(x: Double($0.location.x), y: 1 - Double($0.location.y)) }
        let bounds = Rect2(minX: all.map(\.x).min() ?? left.0.x, minY: all.map(\.y).min() ?? left.0.y,
                           maxX: all.map(\.x).max() ?? right.0.x, maxY: all.map(\.y).max() ?? right.0.y)
        return PersonPose(leftShoulder: left.0, rightShoulder: right.0, head: head, bounds: bounds,
                          quality: Double(min(left.1, right.1)))
    }

    /// Downsample a captured still and detect people in it (reference observation, Auto-frame candidates).
    static func detect(imageData: Data, maxPixel: Int = 1440) -> [PersonPose] {
        guard let cg = ImageTools.downsample(imageData, maxPixel: maxPixel) else { return [] }
        return detect(cgImage: cg)
    }
}

extension Float {
    var asDouble: Double { Double(self) }
}

enum ImageTools {
    static func downsample(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Orientation-normalized review derivative (≤1440 px long edge).
    static func reviewDerivative(from original: Data) -> (Data, Int, Int)? {
        guard let cg = downsample(original, maxPixel: 1440), let jpeg = jpeg(cg, quality: 0.82) else { return nil }
        return (jpeg, cg.width, cg.height)
    }
}

/// Runs on the camera video queue only: throttled JPEG preview encoding and pose sampling.
/// State is confined to that serial queue; settings cross threads through `Mutex`.
final class FrameProcessor: @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var lastPreview = -Double.infinity
    private var lastPose = -Double.infinity
    private var frameID: UInt64 = 0
    private let settings = Mutex(Settings())

    struct Settings {
        var previewEnabled = true
        var poseEnabled = false
        var mediaEpoch: UInt32 = 1
        var previewInterval = 1.0 / 15.0
        var previewWidth: CGFloat = 540
        var previewQuality = 0.5
    }

    let onPreview: @Sendable (PreviewHeader, Data) -> Void
    let onPose: @Sendable (PoseSample) -> Void
    let rollProvider: @Sendable () -> RollSample?

    init(onPreview: @escaping @Sendable (PreviewHeader, Data) -> Void, onPose: @escaping @Sendable (PoseSample) -> Void,
         rollProvider: @escaping @Sendable () -> RollSample? = { nil }) {
        self.onPreview = onPreview
        self.onPose = onPose
        self.rollProvider = rollProvider
    }

    func update(_ change: (inout Settings) -> Void) { settings.withLock { change(&$0) } }

    func process(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let s = settings.withLock { $0 }

        // Pose first so measurements are as fresh as possible; the roll is read for the same moment.
        // Small tolerance: 30 fps frame spacing jitters around the 15 fps / 10 Hz intervals.
        if s.poseEnabled, time - lastPose >= 0.1 - 0.008 {
            lastPose = time
            let roll = rollProvider()
            onPose(PoseSample(time: time, persons: PoseDetector.detect(pixelBuffer: pixelBuffer),
                              imageWidth: CVPixelBufferGetWidth(pixelBuffer), imageHeight: CVPixelBufferGetHeight(pixelBuffer),
                              roll: roll))
        }

        if s.previewEnabled, time - lastPreview >= s.previewInterval - 0.008 {
            lastPreview = time
            let image = CIImage(cvPixelBuffer: pixelBuffer)
            let scale = s.previewWidth / image.extent.width
            let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let options = [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: s.previewQuality]
            if let jpeg = context.jpegRepresentation(of: scaled, colorSpace: colorSpace, options: options) {
                frameID += 1
                let header = PreviewHeader(mediaEpoch: s.mediaEpoch, frameID: frameID, captureTime: time,
                                           width: Int(scaled.extent.width.rounded()), height: Int(scaled.extent.height.rounded()))
                onPreview(header, jpeg)
            }
        }
    }
}
