import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#endif

/// Monitors device Low Power Mode and battery level/charging state so download scheduling
/// can throttle concurrent background activity when power is constrained.
@MainActor
public final class PowerStateMonitor: ObservableObject {
    @Published public private(set) var isLowPowerModeEnabled: Bool
    @Published public private(set) var batteryLevel: Float?
    @Published public private(set) var isChargingOrFull: Bool

    public var shouldThrottleBackgroundWork: Bool {
        if isLowPowerModeEnabled { return true }
        if let level = batteryLevel, level >= 0, level < 0.20, !isChargingOrFull {
            return true
        }
        return false
    }

    private var observers: [NSObjectProtocol] = []
    private let lowPowerProvider: () -> Bool
    private let batteryProvider: () -> (level: Float?, isChargingOrFull: Bool)

    public init(
        lowPowerProvider: (() -> Bool)? = nil,
        batteryProvider: (() -> (level: Float?, isChargingOrFull: Bool))? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        let resolvedLowPower = lowPowerProvider ?? { ProcessInfo.processInfo.isLowPowerModeEnabled }
        let resolvedBattery = batteryProvider ?? { Self.currentDeviceBatteryState() }
        self.lowPowerProvider = resolvedLowPower
        self.batteryProvider = resolvedBattery

        self.isLowPowerModeEnabled = resolvedLowPower()
        let battery = resolvedBattery()
        self.batteryLevel = battery.level
        self.isChargingOrFull = battery.isChargingOrFull

        #if canImport(UIKit) && !os(watchOS)
        if batteryProvider == nil {
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        observers.append(
            notificationCenter.addObserver(
                forName: UIDevice.batteryLevelDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        )
        observers.append(
            notificationCenter.addObserver(
                forName: UIDevice.batteryStateDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        )
        #endif

        observers.append(
            notificationCenter.addObserver(
                forName: .NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        )
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func refresh() {
        isLowPowerModeEnabled = lowPowerProvider()
        let battery = batteryProvider()
        batteryLevel = battery.level
        isChargingOrFull = battery.isChargingOrFull
    }

    private static func currentDeviceBatteryState() -> (level: Float?, isChargingOrFull: Bool) {
        #if canImport(UIKit) && !os(watchOS)
        let device = UIDevice.current
        let level: Float? = device.batteryLevel >= 0 ? device.batteryLevel : nil
        let charging = device.batteryState == .charging || device.batteryState == .full
        return (level, charging)
        #else
        return (nil, true)
        #endif
    }
}
