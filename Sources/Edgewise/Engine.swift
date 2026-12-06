import AppKit
import EdgewiseCore

enum Control: String { case volume, brightness }

/// Joins the pieces: touch frames in, volume or brightness out, with the cursor
/// held still, haptic detents and the on-screen level while a swipe is live.
final class Engine: ObservableObject {
    static let shared = Engine()

    /// False until the app is allowed to listen for touches (Input Monitoring).
    @Published private(set) var hasAccess = true

    private struct Session {
        var pad: UInt
        var control: Control
        var value: Double
        var applied: Double
        var display: CGDirectDisplayID?
        var lock: CGPoint?
        var history: [(time: Double, value: Double)] = []
        var actuator: Actuator?
        var lastFrame = Date()
        /// Last time the finger was actually on the pad (a lift is only confirmed a moment later).
        var lastContact = 0.0
    }

    private let settings = Settings.shared
    private let source = TouchSource.shared
    private let glide = LevelGlide()
    private let buzz = Buzz()
    private var recognizers: [UInt: EdgeRecognizer] = [:]
    private var armedCursor: [UInt: CGPoint] = [:]
    private var session: Session?
    private var watchdog: Timer?
    private lazy var huds: [Control: Hud] = [.volume: Hud(control: .volume), .brightness: Hud(control: .brightness)]

    func start() {
        source.onFrame = { [weak self] pad, touches, time in self?.frame(pad, touches, time) }
        source.onReset = { [weak self] in
            self?.finish(restoreSlow: false)
            self?.recognizers = [:]
        }
        source.onAccess = { [weak self] granted in
            if self?.hasAccess != granted { self?.hasAccess = granted }
        }
        source.start()

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.source.scheduleRestart(after: 2)
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.finish(restoreSlow: false)
        }
    }

    // MARK: - Frames

    /// One frame of fingers from a trackpad (also driven by the self-test).
    func frame(_ pad: Pad, _ touches: [Touch], _ time: Double) {
        guard settings.enabled else {
            if session != nil { finish(restoreSlow: false) }
            recognizers[pad.key] = nil
            return
        }
        var recognizer = recognizers[pad.key] ?? EdgeRecognizer(width: pad.width, height: pad.height)
        recognizer.config.zone = settings.edge.millimetres

        // Only worth asking while something could still be refused.
        let conditions = touches.isEmpty || recognizer.isActive ? Conditions() : Conditions(
            keyIdle: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown),
            buttonDown: CGEventSource.buttonState(.combinedSessionState, button: .left))

        let events = recognizer.process(touches, time: time, conditions: conditions)
        recognizers[pad.key] = recognizer
        if session?.pad == pad.key {
            session?.lastFrame = Date()
            if !touches.isEmpty { session?.lastContact = time }
        }
        // A finger that vanished may only have flickered. If no frame settles it, settle it ourselves.
        if let deadline = recognizer.pendingDeadline {
            let wait = max(0, deadline - time) + 0.012
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, let r = self.recognizers[pad.key], let pending = r.pendingDeadline else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if now > pending { self.frame(pad, [], now) }
            }
        }

        for event in events {
            switch event {
            case .armed(let side):
                armedCursor[pad.key] = CGEvent(source: nil)?.location
                if let t = touches.first {
                    Log.write(String(format: "armed %@ x %.1f y %.1f size %.2f major %.1f", side.rawValue, t.x, t.y, t.size, t.major))
                }
            case .disarmed(let why):
                armedCursor[pad.key] = nil
                if let t = touches.first, why == .palm || why == .typing || why == .button {
                    Log.write(String(format: "edge touch refused: %@ (x %.1f y %.1f size %.2f major %.1f)", why.rawValue, t.x, t.y, t.size, t.major))
                } else {
                    Log.write("  no: \(why.rawValue)")
                }
            case .began(let side):
                begin(pad, side)
            case .moved(let dy, let speed):
                guard session?.pad == pad.key else { break }
                move(pad, dy: dy, speed: speed, time: time)
            case .ended(let slow):
                guard session?.pad == pad.key else { break }
                finish(restoreSlow: slow, lifted: true)
            }
        }
        if session?.pad == pad.key { holdCursor() }
    }

    private func begin(_ pad: Pad, _ side: Side) {
        guard session == nil else { return }   // another trackpad already has a swipe going
        let control: Control = (side == .right) != settings.swapped ? .volume : .brightness
        var display: CGDirectDisplayID?
        let current: Double?
        switch control {
        case .volume:
            current = SystemVolume.get()
        case .brightness:
            display = SystemBrightness.display
            current = display.flatMap { SystemBrightness.get($0) }
        }
        guard let value = current else {
            Log.write("  \(control.rawValue) can't be changed on this output")
            return
        }
        var s = Session(pad: pad.key, control: control, value: value, applied: value, display: display)
        s.actuator = pad.actuator
        s.lastContact = ProcessInfo.processInfo.systemUptime

        // Put the cursor back where it was when the finger landed, and hold it there.
        if let point = armedCursor[pad.key] {
            CGWarpMouseCursorPosition(point)
            CGAssociateMouseAndMouseCursorPosition(0)
            s.lock = CGEvent(source: nil)?.location ?? point   // the warp lands on a whole pixel
        }
        session = s

        Haptics.play(.engage, level: settings.haptics, on: pad.actuator)
        let screen = display.flatMap { SystemBrightness.screen(for: $0) }
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let screen { huds[control]?.show(on: screen, side: side, value: value) }
        Log.write(String(format: "  began %@ at %.2f", control.rawValue, value))

        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            // Frames stopped without a lift (pad vanished, sleep): never leave the cursor held.
            guard let self, let s = self.session, Date().timeIntervalSince(s.lastFrame) > 1.5 else { return }
            self.finish(restoreSlow: false)
            self.recognizers[s.pad] = nil
        }
    }

    private func move(_ pad: Pad, dy: Double, speed: Double, time: Double) {
        guard var s = session else { return }
        let before = s.value
        let step = glide.apply(value: s.value, dy: dy, speed: speed)
        s.value = step.value
        apply(&s)
        s.history.append((time, s.value))
        s.history.removeAll { time - $0.time > 0.25 }
        huds[s.control]?.update(s.value)

        if step.hitLimit {
            buzz.stop()
            Haptics.play(.limit, level: settings.haptics, on: pad.actuator, top: s.value >= 1)
            huds[s.control]?.bump(up: s.value >= 1)
        } else if step.value != before {
            // Vibrates for as long as the level is actually changing.
            buzz.drive(on: pad.actuator, level: settings.haptics, gap: settings.pulseGap, speed: speed, value: s.value)
        }
        session = s
    }

    private func finish(restoreSlow: Bool, lifted: Bool = false) {
        guard var s = session else { return }
        session = nil
        buzz.stop()
        watchdog?.invalidate()
        watchdog = nil
        // A finger that was nearly still wobbles as it peels off: go back to where it rested.
        if restoreSlow, let settled = s.history.last(where: { s.lastContact - $0.time >= 0.045 }) {
            s.value = settled.value
        }
        if lifted { Haptics.play(.release, level: settings.haptics, on: s.actuator) }
        apply(&s, force: true)
        if s.control == .brightness, let display = s.display { SystemBrightness.commit(s.value, on: display) }
        if s.lock != nil { CGAssociateMouseAndMouseCursorPosition(1) }
        huds[s.control]?.update(s.value)
        huds[s.control]?.hide(after: 0.9)
        Log.write(String(format: "  ended at %.2f", s.value))
    }

    private func apply(_ s: inout Session, force: Bool = false) {
        // Skip changes too small to hear or see, but always land exactly on the ends.
        let worthIt = s.value != s.applied && (abs(s.value - s.applied) >= 0.002 || s.value == 0 || s.value == 1)
        guard force || worthIt else { return }
        switch s.control {
        case .volume: SystemVolume.set(s.value)
        case .brightness: if let display = s.display { SystemBrightness.set(s.value, on: display) }
        }
        s.applied = s.value
    }

    /// Backstop for the cursor hold: if anything moved it, put it back.
    private func holdCursor() {
        guard let lock = session?.lock, let now = CGEvent(source: nil)?.location else { return }
        if abs(now.x - lock.x) > 0.5 || abs(now.y - lock.y) > 0.5 { CGWarpMouseCursorPosition(lock) }
    }
}
