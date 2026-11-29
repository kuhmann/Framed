import CoreMotion
import Foundation

/// Reads how far the phone is rolled away from level while held upright.
final class LevelMeter: ObservableObject {
    /// Roll in radians. Positive means the phone is turned clockwise.
    @Published private(set) var roll: Double = 0
    @Published private(set) var isLevel = false
    @Published private(set) var isUpright = false

    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self = self, let gravity = motion?.gravity else { return }
            let upright = abs(gravity.z) < 0.8
            let angle = atan2(gravity.x, -gravity.y)
            self.roll += (angle - self.roll) * 0.25
            let degrees = abs(self.roll) * 180 / .pi
            // Separate enter and exit thresholds stop the level state from flickering.
            let level = self.isLevel ? degrees < 1.5 : degrees < 0.8
            if level != self.isLevel { self.isLevel = level }
            if upright != self.isUpright { self.isUpright = upright }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }
}
