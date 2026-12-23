import Foundation
import IOKit
import IOKit.ps

/// Event-driven IOKit observer for `IOPMrootDomain` / `AppleClamshellState`.
/// Consumes 0% CPU when idle by receiving kernel interest notifications instead of polling.
final class LidSensorMonitor {
    private var notifyPort: IONotificationPortRef?
    private var notification: io_object_t = 0
    private var service: io_service_t = 0
    private let onStateChange: (Bool) -> Void

    init(onStateChange: @escaping (Bool) -> Void) {
        self.onStateChange = onStateChange
        start()
    }

    deinit {
        stop()
    }

    private func start() {
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != 0 else { return }
        self.service = rootDomain

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            IOObjectRelease(rootDomain)
            self.service = 0
            return
        }
        self.notifyPort = port
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceInterestCallback = { refcon, service, _, _ in
            guard let refcon else { return }
            let monitor = Unmanaged<LidSensorMonitor>.fromOpaque(refcon).takeUnretainedValue()
            let closed = LidSensorMonitor.readLidState(from: service)
            monitor.onStateChange(closed)
        }

        let kr = IOServiceAddInterestNotification(
            port,
            rootDomain,
            kIOGeneralInterest,
            callback,
            refcon,
            &notification
        )
        if kr != KERN_SUCCESS {
            stop()
        }
    }

    func stop() {
        if notification != 0 {
            IOObjectRelease(notification)
            notification = 0
        }
        if let port = notifyPort {
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
        if service != 0 {
            IOObjectRelease(service)
            service = 0
        }
    }

    static func readLidState(from service: io_service_t) -> Bool {
        guard let prop = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool else {
            return false
        }
        return prop
    }

    static func readCurrentLidClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        return readLidState(from: service)
    }

    /// Returns true on MacBooks (where `AppleClamshellState` exists) and false on desktop Macs
    /// such as Mac mini, Mac Studio, Mac Pro, and iMac.
    static func hasLidSensor() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() != nil
    }
}

/// Event-driven IOKit observer for AC/Battery power source and charge level changes (0% idle CPU).
final class PowerSourceMonitor {
    private var runLoopSource: CFRunLoopSource?
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let monitor = Unmanaged<PowerSourceMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.onChange()
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() {
            self.runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
    }

    deinit {
        stop()
    }
}
