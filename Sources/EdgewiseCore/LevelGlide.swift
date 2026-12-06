import Foundation

/// Turns finger travel into a 0...1 level. Slow fingers get fine control,
/// quick ones cover the whole range in one swipe.
public struct LevelGlide: Sendable {
    /// Millimetres for the full range at gain 1.
    public var travel = 70.0
    /// Fine haptic detents across the range (64 = the system's quarter steps).
    public var steps = 64
    /// Every this many detents is a firmer one, so the hand can count eighths.
    public var majorEvery = 8
    public var slowSpeed = 12.0, fastSpeed = 200.0   // mm/s
    public var slowGain = 0.4, fastGain = 1.6

    public struct Step: Equatable, Sendable {
        public var value: Double
        /// Detents crossed by this move.
        public var ticks: Int
        /// One of them was a firmer, every-eighth detent.
        public var major: Bool
        /// The move ran into 0 or 1 (reported once, on arrival).
        public var hitLimit: Bool
    }

    public init() {}

    public func gain(speed: Double) -> Double {
        let s = min(max(speed, slowSpeed), fastSpeed)
        let t = log(s / slowSpeed) / log(fastSpeed / slowSpeed)
        return slowGain + (fastGain - slowGain) * (t * t * (3 - 2 * t))
    }

    public func apply(value: Double, dy: Double, speed: Double) -> Step {
        let old = min(max(value, 0), 1)
        let new = min(max(old + dy / travel * gain(speed: speed), 0), 1)
        func detent(_ v: Double) -> Int { min(steps - 1, Int(v * Double(steps))) }
        let atLimit = new == 0 || new == 1
        let from = detent(old), to = detent(new)
        return Step(value: new, ticks: abs(to - from), major: from / majorEvery != to / majorEvery,
                    hitLimit: atLimit && new != old)
    }
}
