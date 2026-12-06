import AppKit
import IOKit
import IOKit.hid
import EdgewiseCore

/// A trackpad we have seen touches from.
struct Pad {
    let key: UInt
    let width: Double        // mm
    let height: Double       // mm
    let actuator: Actuator?
}

/// Finger positions from every trackpad.
///
/// The system sends a gesture event (type 29) for each frame of touches, with
/// every finger's position on the pad. A listen-only event tap sees them
/// whichever app is in front; that needs the Input Monitoring permission.
/// (MultitouchSupport's contact callbacks, the usual private route, deliver
/// nothing on macOS 27: checked 2026-12-05 with a finger on the pad.)
final class TouchSource {
    static let shared = TouchSource()

    /// (pad, fingers touching it, event time in seconds)
    var onFrame: ((Pad, [Touch], Double) -> Void)?
    /// Listening stopped or restarted: drop any swipe in progress.
    var onReset: (() -> Void)?
    /// Whether we are allowed to listen (Input Monitoring).
    var onAccess: ((Bool) -> Void)?
    private(set) var hasAccess = false

    private var pads: [UInt: Pad] = [:]
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var accessTimer: Timer?
    private var actuators: [(width: Double, height: Double, actuator: Actuator)] = []
    private var notifyPort: IONotificationPortRef?
    private var pendingRestart: DispatchWorkItem?
    private var sampled = 0

    func start() {
        loadActuators()
        watchDevices()
        if !startTap() {
            // Shows the system prompt the first time and lists the app under Input Monitoring.
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            Log.write("waiting for Input Monitoring permission")
            accessTimer?.invalidate()
            accessTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
                if self?.startTap() == true { timer.invalidate() }
            }
        }
    }

    /// Trackpads come and go (Magic Trackpad, sleep). Refresh shortly after things settle.
    func scheduleRestart(after delay: TimeInterval = 1) {
        pendingRestart?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.onReset?()
            self.pads = [:]
            self.loadActuators()
            if let tap = self.tap { CGEvent.tapEnable(tap: tap, enable: true) }
        }
        pendingRestart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The haptic actuator of the trackpad with this surface, if it has one.
    func actuator(width: Double, height: Double) -> Actuator? {
        actuators.first { abs($0.width - width) < 3 && abs($0.height - height) < 3 }?.actuator
    }

    // MARK: - Event tap

    @discardableResult
    private func startTap() -> Bool {
        if tap != nil { return true }
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted,
              let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: CGEventMask(1) << 29, callback: tapCallback, userInfo: nil)
        else {
            if hasAccess { hasAccess = false }
            onAccess?(false)
            return false
        }
        tap = port
        tapSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        hasAccess = true
        onAccess?(true)
        Log.write("listening for touches")
        return true
    }

    fileprivate func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    fileprivate func handle(_ event: CGEvent) {
        guard let ns = NSEvent(cgEvent: event) else { return }
        let all = ns.allTouches()
        guard !all.isEmpty else { return }

        if sampled < 12 {
            sampled += 1
            Log.write("raw " + all.map { String(format: "phase %lu (%.3f, %.3f) pad %.0fx%.0f resting %d", $0.phase.rawValue,
                                                $0.normalizedPosition.x, $0.normalizedPosition.y, $0.deviceSize.width, $0.deviceSize.height,
                                                $0.isResting ? 1 : 0) }.joined(separator: " | "))
        }

        // One frame per trackpad. A pad is told apart by its size (in points, 72 to the inch).
        var frames: [UInt: (size: NSSize, touches: [Touch])] = [:]
        for touch in all {
            let size = touch.deviceSize
            let width = Double(size.width) * 25.4 / 72, height = Double(size.height) * 25.4 / 72
            // Skips touch surfaces that are not trackpads (too big or too small).
            guard (40...250).contains(width), (30...200).contains(height) else { continue }
            let key = UInt(size.width.rounded()) * 10_000 + UInt(size.height.rounded())
            var frame = frames[key] ?? (size, [])
            // Fingers that have lifted are still listed once, as ended.
            if !touch.phase.isDisjoint(with: [.began, .moved, .stationary]) {
                frame.touches.append(Touch(id: Int32(truncatingIfNeeded: touch.identity.hash),
                                           x: Double(touch.normalizedPosition.x) * width,
                                           y: Double(touch.normalizedPosition.y) * height,
                                           size: 1,
                                           // The system's own verdict on palms and resting thumbs.
                                           major: touch.isResting ? 99 : 9))
            }
            frames[key] = frame
        }
        for (key, frame) in frames {
            let pad: Pad
            if let known = pads[key] {
                pad = known
            } else {
                let width = Double(frame.size.width) * 25.4 / 72, height = Double(frame.size.height) * 25.4 / 72
                pad = Pad(key: key, width: width, height: height, actuator: actuator(width: width, height: height))
                pads[key] = pad
                Log.write(String(format: "pad %.0f x %.0f mm haptics %@", width, height, pad.actuator != nil ? "yes" : "no"))
            }
            onFrame?(pad, frame.touches, ns.timestamp)
        }
    }

    // MARK: - Haptic actuators (MultitouchSupport)

    private func loadActuators() {
        actuators = []
        guard let mt = MT.shared, let list = mt.createList()?.takeRetainedValue() else { return }
        for i in 0..<CFArrayGetCount(list) {
            guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
            let device = UnsafeMutableRawPointer(mutating: raw)
            var w: Int32 = 0, h: Int32 = 0
            var id: UInt64 = 0
            guard mt.surface(device, &w, &h) == 0, mt.deviceID(device, &id) == 0,
                  let actuator = Actuator(deviceID: id) else { continue }
            actuators.append((Double(w) / 100, Double(h) / 100, actuator))
        }
    }

    private func watchDevices() {
        guard notifyPort == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let changed: IOServiceMatchingCallback = { _, iterator in
            while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
            TouchSource.shared.scheduleRestart()
        }
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(port, kind, IOServiceMatching("AppleMultitouchDevice"),
                                                   changed, nil, &iterator) == KERN_SUCCESS else { continue }
            // Draining the iterator arms the notification.
            while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
        }
    }
}

private let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        TouchSource.shared.reenable()
    } else if type.rawValue == 29 {
        TouchSource.shared.handle(event)
    }
    return Unmanaged.passUnretained(event)
}

/// The MultitouchSupport calls still used: finding each trackpad's haptic actuator.
struct MT {
    typealias Device = UnsafeMutableRawPointer
    let createList: @convention(c) () -> Unmanaged<CFArray>?
    let surface: @convention(c) (Device, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
    let deviceID: @convention(c) (Device, UnsafeMutablePointer<UInt64>) -> Int32
    let actuatorCreate: @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    let actuatorOpen: @convention(c) (CFTypeRef) -> Int32
    let actuatorClose: @convention(c) (CFTypeRef) -> Int32
    let actuate: @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    static let shared: MT? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW) else { return nil }
        func f<T>(_ name: String) -> T? { dlsym(h, name).map { unsafeBitCast($0, to: T.self) } }
        guard let a: @convention(c) () -> Unmanaged<CFArray>? = f("MTDeviceCreateList"),
              let b: @convention(c) (Device, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32 = f("MTDeviceGetSensorSurfaceDimensions"),
              let c: @convention(c) (Device, UnsafeMutablePointer<UInt64>) -> Int32 = f("MTDeviceGetDeviceID"),
              let j: @convention(c) (UInt64) -> Unmanaged<CFTypeRef>? = f("MTActuatorCreateFromDeviceID"),
              let k: @convention(c) (CFTypeRef) -> Int32 = f("MTActuatorOpen"),
              let l: @convention(c) (CFTypeRef) -> Int32 = f("MTActuatorClose"),
              let m: @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32 = f("MTActuatorActuate")
        else { return nil }
        return MT(createList: a, surface: b, deviceID: c, actuatorCreate: j, actuatorOpen: k, actuatorClose: l, actuate: m)
    }()
}
