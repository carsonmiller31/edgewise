import AppKit

/// The Force Touch actuator of one trackpad. Firing it directly gives a choice
/// of click strengths; NSHapticFeedbackManager only offers three faint ones.
final class Actuator {
    private let ref: CFTypeRef
    private var open = false
    private static var reported = false

    init?(deviceID: UInt64) {
        guard let mt = MT.shared, let ref = mt.actuatorCreate(deviceID)?.takeRetainedValue() else { return nil }
        self.ref = ref
        open = mt.actuatorOpen(ref) == 0
        if !open { return nil }
    }

    /// The first trackpad that has an actuator (the self-test's stand-in).
    static func builtIn() -> Actuator? {
        guard let mt = MT.shared, let list = mt.createList()?.takeRetainedValue() else { return nil }
        for i in 0..<CFArrayGetCount(list) {
            guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
            var id: UInt64 = 0
            if mt.deviceID(UnsafeMutableRawPointer(mutating: raw), &id) == 0, let actuator = Actuator(deviceID: id) { return actuator }
        }
        return nil
    }

    deinit { if open { _ = MT.shared?.actuatorClose(ref) } }

    /// Built-in waveforms: 3 light, 4 medium, 6 strong.
    func fire(_ id: Int32) {
        guard let mt = MT.shared else { return }
        let result = mt.actuate(ref, id, 0, 0, 0)
        if !Actuator.reported { Actuator.reported = true; Log.write("first haptic: waveform \(id) result \(result)") }
        if result != 0 {
            // The actuator drops after sleep: reopen once and retry.
            _ = mt.actuatorClose(ref)
            open = mt.actuatorOpen(ref) == 0
            if open { _ = mt.actuate(ref, id, 0, 0, 0) }
        }
    }
}

enum HapticLevel: String, CaseIterable, Identifiable {
    case off, soft, medium, strong
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Off"
        case .soft: "Soft"
        case .medium: "Medium"
        case .strong: "Strong"
        }
    }
}

/// The gap between the buzz's pulses.
enum PulseGap: String, CaseIterable, Identifiable {
    case tight, medium, wide
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tight: "Tight"
        case .medium: "Medium"
        case .wide: "Wide"
        }
    }
    /// Seconds between pulses for a slow finger and for a quick one.
    var seconds: (slow: Double, fast: Double) {
        switch self {
        case .tight: (0.014, 0.010)
        case .medium: (0.028, 0.020)
        case .wide: (0.046, 0.032)
        }
    }
}

/// The single moments of a swipe that are felt. The movement itself is `Buzz`.
enum Haptic {
    case engage    // the swipe is claimed
    case limit     // ran into 0 or 100%
    case release   // finger lifted
}

enum Haptics {
    /// The trackpad's built-in waveforms (from MultitouchSupport's actuation table):
    /// 15 is a soft 100 Hz tap with no click in it, 1 and 3 a light thud, 2 and 4 a
    /// full click, 6 a deep one. 0 plays nothing.
    private static func waveform(_ haptic: Haptic, _ level: HapticLevel) -> Int32 {
        switch (level, haptic) {
        case (.off, _): 0
        case (.soft, .engage): 3
        case (.soft, .limit): 4
        case (.soft, .release): 0
        case (.medium, .engage), (.strong, .engage): 4
        case (.medium, .limit), (.strong, .limit): 6
        case (.medium, .release), (.strong, .release): 1
        }
    }

    /// How hard the buzz is at 0% and at 100%, on the scale of the waveforms'
    /// amplitudes (see `Buzz.ladder`). It climbs with the level.
    static func buzzRange(_ level: HapticLevel) -> (low: Double, high: Double)? {
        switch level {
        case .off: nil
        case .soft: (10, 24)
        case .medium: (13, 34)
        case .strong: (16, 43)
        }
    }

    /// `top` only matters for `.limit`: the knock at 100% is deeper than the one at 0%.
    static func play(_ haptic: Haptic, level: HapticLevel, on actuator: Actuator?, top: Bool = true) {
        guard level != .off else { return }
        if let actuator {
            var id = waveform(haptic, level)
            if haptic == .limit, !top { id = level == .soft ? 3 : 4 }
            if id != 0 { actuator.fire(id) }
            // The end of the range is a double knock, so it stands out from the buzz before it.
            if haptic == .limit, id != 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) { actuator.fire(id) }
            }
            return
        }
        // A trackpad whose actuator we can't reach: the system's faint patterns.
        switch haptic {
        case .engage: NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        case .limit: NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        case .release: break
        }
    }
}

/// A vibration while the level is moving: built-in waveforms fired in a steady
/// run, a little faster for a quick finger (the spacing is the Pulse Gap setting). It stops the moment the finger does, and it gets harder as the level
/// rises. (The owner found detent ticks "steppy" and asked for a strong, fast
/// burst, then for it to grow with the level, 2026-12-05.)
final class Buzz {
    /// The waveforms from gentlest to hardest, with their amplitudes in the
    /// trackpad's own table (15 has no click in it at all; 10 is a guess at where it sits).
    private static let ladder: [(waveform: Int32, amplitude: Double)] = [(15, 10), (3, 20), (4, 35), (6, 50)]

    private var timer: DispatchSourceTimer?
    private var actuator: Actuator?
    private var strength = 0.0
    private var period = 0.012
    private var until = 0.0
    private var carry = 0.0

    /// Call on every change of level. `speed` is the finger's in mm/s, `value` the level (0...1).
    func drive(on actuator: Actuator?, level: HapticLevel, gap: PulseGap, speed: Double, value: Double) {
        guard let actuator, let range = Haptics.buzzRange(level) else { return }
        self.actuator = actuator
        strength = range.low + (range.high - range.low) * min(max(value, 0), 1)
        let t = min(max((speed - 20) / 130, 0), 1)
        period = gap.seconds.slow + (gap.seconds.fast - gap.seconds.slow) * t
        until = ProcessInfo.processInfo.systemUptime + max(0.05, period * 1.5)
        if timer == nil {
            pulse()
            schedule()
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    /// There are only four strengths of waveform, so anything in between is a mix
    /// of the two either side: at 70+ pulses a second the hand feels the average.
    private func pulse() {
        let ladder = Buzz.ladder
        let upper = ladder.firstIndex { $0.amplitude >= strength } ?? ladder.count - 1
        guard upper > 0 else { actuator?.fire(ladder[0].waveform); return }
        let low = ladder[upper - 1], high = ladder[upper]
        carry += min(max((strength - low.amplitude) / (high.amplitude - low.amplitude), 0), 1)
        if carry >= 1 {
            carry -= 1
            actuator?.fire(high.waveform)
        } else {
            actuator?.fire(low.waveform)
        }
    }

    private func schedule() {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now() + period, leeway: .nanoseconds(0))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.timer = nil
            // No change of level for a moment: the finger has stopped.
            guard ProcessInfo.processInfo.systemUptime < self.until else { return }
            self.pulse()
            self.schedule()
        }
        self.timer = timer
        timer.resume()
    }
}
