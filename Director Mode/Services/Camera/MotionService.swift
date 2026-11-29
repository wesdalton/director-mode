import CoreMotion
import Foundation
import Synchronization

struct RollSample: Sendable, Equatable {
    /// Physical clockwise roll in radians (display basis), nil when gravity is not observable in the screen plane.
    var roll: Double?
    var time: Double
}

/// Photographer-only gravity sampling for the Rotate cue (§14.2 step 5).
/// `CMMotionManager` is started and stopped from the main actor; the latest sample crosses threads via `Mutex`.
final class MotionService: @unchecked Sendable {
    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    /// Generation guards against a queued update landing after stop().
    private let latestSample = Mutex<(generation: Int, sample: RollSample?)>((0, nil))
    static let minimumProjectedGravity = 0.25

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    @MainActor func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        queue.maxConcurrentOperationCount = 1
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        // @Sendable: this runs on the motion queue; without it the closure would inherit main-actor isolation.
        let generation = latestSample.withLock { $0.generation }
        manager.startDeviceMotionUpdates(to: queue) { @Sendable [weak self] motion, _ in
            guard let self, let motion else { return }
            let sample = Self.roll(fromGravityX: motion.gravity.x, y: motion.gravity.y, time: motion.timestamp)
            self.latestSample.withLock { if $0.generation == generation { $0.sample = sample } }
        }
    }

    @MainActor func stop() {
        manager.stopDeviceMotionUpdates()
        latestSample.withLock { $0 = ($0.generation + 1, nil) }
    }

    var latest: RollSample? { latestSample.withLock { $0.sample } }

    /// Clockwise roll as seen facing the screen: atan2(g.x, −g.y). Upright portrait is 0.
    static func roll(fromGravityX x: Double, y: Double, time: Double) -> RollSample {
        let projected = (x * x + y * y).squareRoot()
        guard projected >= minimumProjectedGravity else { return RollSample(roll: nil, time: time) }
        return RollSample(roll: atan2(x, -y), time: time)
    }
}
