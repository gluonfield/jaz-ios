import CoreMotion
import SwiftUI
import UIKit

/// Where gravity readings come from: the phone's motion sensors, or a test's
/// own. A reading is gravity as the screen sees it, x toward its right edge
/// and y toward its bottom, each -1...1.
protocol GravitySensor: AnyObject {
    func start(_ deliver: @escaping @MainActor (SIMD2<Double>) -> Void)
    func stop()
}

/// How far the phone leans from the way it has been held, for views that
/// answer to it. One store runs the motion sensors for the whole app, only
/// while a view follows it and the app is in front, and never in Low Power
/// Mode. Views leave it alone under Reduce Motion.
@Observable
final class DeviceTilt {
    static let shared = DeviceTilt(sensor: MotionGravitySensor())

    /// A phone held level, for pictures drawn off screen.
    static let level = DeviceTilt()

    /// -1...1 on each axis, positive x when the screen's right side is
    /// raised and positive y when its bottom is. It eases toward the phone's
    /// lean and settles back to zero as a new way of holding the phone
    /// becomes the usual one.
    private(set) var lean: SIMD2<Double>

    @ObservationIgnored private let sensor: (any GravitySensor)?
    @ObservationIgnored private let powerSaving: () -> Bool
    @ObservationIgnored private var followers = 0
    @ObservationIgnored private var inFront = true
    @ObservationIgnored private var running = false
    @ObservationIgnored private var rest: SIMD2<Double>?
    @ObservationIgnored private var eased: SIMD2<Double>
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// Readings a second; the faces that follow draw no faster.
    static let rate = 30.0
    /// The change in gravity that counts as leaning all the way: about 20°.
    private static let reach = 0.35
    /// The share of the way to the phone's lean each reading moves.
    private static let ease = 0.18
    /// The share of the way the usual hold moves to the current one each
    /// reading, which takes about five seconds.
    private static let settle = 1 / (rate * 5)
    /// The smallest change worth drawing, so a phone held still draws nothing.
    private static let step = 0.02

    /// Without a sensor the lean stays as given, which poses a picture.
    init(
        sensor: (any GravitySensor)? = nil,
        lean: SIMD2<Double> = .zero,
        notifications: NotificationCenter = .default,
        powerSaving: @escaping () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    ) {
        self.sensor = sensor
        self.lean = lean
        self.powerSaving = powerSaving
        eased = lean
        guard sensor != nil else { return }
        inFront = UIApplication.shared.applicationState == .active
        let names = [
            UIApplication.didBecomeActiveNotification,
            UIApplication.willResignActiveNotification,
            .NSProcessInfoPowerStateDidChange,
        ]
        observers = names.map { name in
            notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.appChanged(name)
                }
            }
        }
    }

    private func appChanged(_ name: Notification.Name) {
        switch name {
        case UIApplication.didBecomeActiveNotification: inFront = true
        case UIApplication.willResignActiveNotification: inFront = false
        default: break
        }
        refresh()
    }

    /// Keeps the sensors on for one view until its task is cancelled.
    func follow() async {
        followers += 1
        refresh()
        defer {
            followers -= 1
            refresh()
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    private func refresh() {
        let wanted = followers > 0 && inFront && !powerSaving()
        guard let sensor, wanted != running else { return }
        running = wanted
        if wanted {
            // The hold is measured afresh, and the lean eases to it from
            // wherever it stopped.
            rest = nil
            sensor.start { [weak self] gravity in
                self?.take(gravity)
            }
        } else {
            sensor.stop()
        }
    }

    private func take(_ gravity: SIMD2<Double>) {
        let held = rest.map { $0 + (gravity - $0) * Self.settle } ?? gravity
        rest = held
        // Light comes from above, so it moves toward the raised side.
        let target = ((held - gravity) / Self.reach).clamped(lowerBound: SIMD2(repeating: -1), upperBound: SIMD2(repeating: 1))
        eased += (target - eased) * Self.ease
        let change = eased - lean
        if max(abs(change.x), abs(change.y)) >= Self.step {
            lean = eased
        }
    }
}

extension EnvironmentValues {
    /// The tilt a view answers to: the phone's, unless a picture or a test
    /// poses its own.
    @Entry var deviceTilt: DeviceTilt = .shared
}

/// Gravity from Core Motion, turned to the way the interface faces.
final class MotionGravitySensor: GravitySensor {
    private let manager = CMMotionManager()

    func start(_ deliver: @escaping @MainActor (SIMD2<Double>) -> Void) {
        guard manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1 / DeviceTilt.rate
        manager.startDeviceMotionUpdates(to: .main) { motion, _ in
            guard let gravity = motion?.gravity else { return }
            let device = SIMD2(gravity.x, gravity.y)
            MainActor.assumeIsolated {
                deliver(Self.screen(device, facing: Self.interfaceOrientation))
            }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }

    /// Core Motion measures along the device: x toward its right edge and y
    /// toward its top, whichever way the interface is turned.
    static func screen(_ device: SIMD2<Double>, facing orientation: UIInterfaceOrientation) -> SIMD2<Double> {
        switch orientation {
        case .portraitUpsideDown: SIMD2(-device.x, device.y)
        case .landscapeLeft: SIMD2(device.y, device.x)
        case .landscapeRight: SIMD2(-device.y, -device.x)
        default: SIMD2(device.x, -device.y)
        }
    }

    private static var interfaceOrientation: UIInterfaceOrientation {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.effectiveGeometry.interfaceOrientation ?? .portrait
    }
}
