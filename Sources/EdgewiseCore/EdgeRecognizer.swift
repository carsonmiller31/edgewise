import Foundation

public enum Side: String, Sendable { case left, right }

/// One finger on the pad, in millimetres from the pad's bottom-left corner.
public struct Touch: Sendable, Equatable {
    public var id: Int32
    public var x: Double
    public var y: Double
    /// Contact strength as the pad reports it (drops as a finger lifts).
    public var size: Double
    /// Long axis of the contact ellipse in mm (palms are big).
    public var major: Double

    public init(id: Int32, x: Double, y: Double, size: Double = 1, major: Double = 9) {
        self.id = id; self.x = x; self.y = y; self.size = size; self.major = major
    }
}

/// What the rest of the system is doing, sampled by the caller each frame.
public struct Conditions: Sendable {
    /// Seconds since the last key went down.
    public var keyIdle: Double
    public var buttonDown: Bool

    public init(keyIdle: Double = 60, buttonDown: Bool = false) {
        self.keyIdle = keyIdle; self.buttonDown = buttonDown
    }
}

public enum Rejection: String, Sendable {
    case typing, button, palm        // refused on landing
    case tap, secondFinger, leftZone, drift, timeout
}

public enum EdgeEvent: Equatable, Sendable {
    /// A lone finger landed on an edge strip. Nothing is claimed yet.
    case armed(Side)
    /// The edge touch turned out to be something else.
    case disarmed(Rejection)
    /// The finger slid along the edge: the swipe is ours until it lifts.
    case began(Side)
    /// Vertical travel in mm since the last event (up is positive) and the finger's speed in mm/s.
    case moved(dy: Double, speed: Double)
    /// The finger lifted. `slow` means it was barely moving, so lift-off wobble should be undone.
    case ended(slow: Bool)
}

public struct RecognizerConfig: Sendable {
    /// Width of each edge strip in mm. A touch must land inside it.
    public var zone = 8.0
    /// How far past the strip a touch may wander before the swipe is claimed.
    public var zoneExit = 6.0
    /// Vertical travel (mm) that claims the swipe...
    public var slop = 4.5
    /// ...which must happen inside this many seconds (a slow drift never adds up).
    public var window = 0.35
    /// No claim before the touch is this old, so a second finger has time to land.
    public var dwell = 0.05
    /// A touch that rests this long without swiping is a resting hand.
    public var patience = 1.2
    /// Sideways travel allowed per unit of vertical travel.
    public var straightness = 0.5
    /// Total sideways travel (mm) allowed before the claim, measured once the landing has settled.
    public var maxDrift = 7.0
    /// Seconds of keyboard silence required (palms land while typing).
    public var keyQuiet = 0.45
    public var maxMajor = 20.0
    /// Dead band (mm) that swallows sensor jitter and direction-change noise.
    public var backlash = 0.25
    /// A contact weaker than this share of its running average is lifting: ignore its motion.
    public var liftRatio = 0.65
    /// Frames further apart than this are not joined into one movement.
    public var maxGap = 0.25
    /// Below this speed (mm/s) a lift counts as slow.
    public var slowLift = 45.0
    /// At the very edge a finger is half off the pad and the contact flickers: it
    /// vanishes for a frame and comes back as a new touch. A touch that reappears
    /// within this many seconds, this close (mm), is the same finger.
    public var stitch = 0.07
    public var stitchRadius = 10.0

    public init() {}
}

/// Turns raw trackpad frames into edge swipes. Pure: the caller supplies time.
public struct EdgeRecognizer: Sendable {
    public var config: RecognizerConfig
    public var width: Double
    public var height: Double

    private struct Sample { var time, x, y: Double }
    private struct Armed {
        var id: Int32, side: Side, start: Double, startX: Double
        var samples: [Sample]
        var lostAt: Double?
    }
    private struct Active {
        var id: Int32
        var lastX: Double
        var lastY: Double       // raw
        var filteredY: Double   // after backlash
        var sizeAverage: Double
        var lastTime: Double
        var speed: Double
        var lostAt: Double?
    }
    private enum Phase { case idle, armed(Armed), active(Active) }

    private var phase = Phase.idle
    private var present: Set<Int32> = []

    public init(width: Double, height: Double, config: RecognizerConfig = .init()) {
        self.width = width; self.height = height; self.config = config
    }

    public var isActive: Bool { if case .active = phase { true } else { false } }

    /// While a touch has vanished and might still come back, the time by which the
    /// caller must feed another frame (an empty one will do) so the lift is noticed.
    public var pendingDeadline: Double? {
        switch phase {
        case .idle: nil
        case .armed(let a): a.lostAt.map { $0 + config.stitch }
        case .active(let a): a.lostAt.map { $0 + config.stitch }
        }
    }

    /// Forget everything (device restarted, app switched off).
    public mutating func reset() { phase = .idle; present = [] }

    /// Feed one frame: every finger currently touching the pad.
    public mutating func process(_ touches: [Touch], time: Double, conditions: Conditions) -> [EdgeEvent] {
        defer { present = Set(touches.map(\.id)) }
        switch phase {
        case .idle:
            // Only a finger that lands alone, on an empty pad, inside a strip.
            guard present.isEmpty, touches.count == 1, let t = touches.first, let side = side(of: t) else { return [] }
            if conditions.keyIdle < config.keyQuiet { return [.disarmed(.typing)] }
            if conditions.buttonDown { return [.disarmed(.button)] }
            if t.major > config.maxMajor { return [.disarmed(.palm)] }
            phase = .armed(Armed(id: t.id, side: side, start: time, startX: t.x,
                                 samples: [Sample(time: time, x: t.x, y: t.y)]))
            return [.armed(side)]

        case .armed(var a):
            func reject(_ why: Rejection) -> [EdgeEvent] { phase = .idle; return [.disarmed(why)] }
            guard let t = touches.first(where: { $0.id == a.id })
                    ?? returning(to: a.samples.last.map { ($0.x, $0.y) }, lostAt: a.lostAt, in: touches, time: time) else {
                // Gone: a tap, unless it comes straight back.
                let lostAt = a.lostAt ?? time
                if !touches.isEmpty || time - lostAt > config.stitch { return reject(touches.isEmpty ? .tap : .secondFinger) }
                a.lostAt = lostAt
                phase = .armed(a)
                return []
            }
            a.id = t.id
            a.lostAt = nil
            if touches.count > 1 { return reject(.secondFinger) }
            if conditions.buttonDown { return reject(.button) }
            if conditions.keyIdle < config.keyQuiet { return reject(.typing) }
            if t.major > config.maxMajor { return reject(.palm) }
            let depth = a.side == .left ? t.x : width - t.x
            if depth > config.zone + config.zoneExit { return reject(.leftZone) }
            // A landing finger's centre shifts as it flattens: only count drift after that.
            if time - a.start < config.dwell { a.startX = t.x }
            if abs(t.x - a.startX) > config.maxDrift { return reject(.drift) }
            if time - a.start > config.patience { return reject(.timeout) }

            a.samples.append(Sample(time: time, x: t.x, y: t.y))
            while a.samples.count > 1, time - a.samples[0].time > config.window { a.samples.removeFirst() }
            let from = a.samples[0]
            let dy = t.y - from.y, dx = t.x - from.x
            if abs(dy) >= config.slop, abs(dx) <= config.straightness * abs(dy), time - a.start >= config.dwell {
                let elapsed = max(time - from.time, 0.001)
                phase = .active(Active(id: t.id, lastX: t.x, lastY: t.y, filteredY: t.y, sizeAverage: t.size,
                                       lastTime: time, speed: abs(dy) / elapsed))
                return [.began(a.side)]
            }
            phase = .armed(a)
            return []

        case .active(var a):
            guard let t = touches.first(where: { $0.id == a.id })
                    ?? returning(to: (a.lastX, a.lastY), lostAt: a.lostAt, in: touches, time: time) else {
                // Lifted, unless the contact only flickered and is back within a moment.
                let lostAt = a.lostAt ?? time
                if time - lostAt > config.stitch {
                    phase = .idle
                    return [.ended(slow: a.speed < config.slowLift)]
                }
                a.lostAt = lostAt
                phase = .active(a)
                return []
            }
            a.id = t.id
            a.lostAt = nil
            let dt = time - a.lastTime
            guard dt > 0 else { phase = .active(a); return [] }
            defer { a.lastTime = time; a.lastX = t.x; a.lastY = t.y; phase = .active(a) }

            let lifting = t.size < a.sizeAverage * config.liftRatio
            a.sizeAverage += (t.size - a.sizeAverage) * 0.08
            if dt > config.maxGap || lifting {
                // Don't trust this position; re-anchor so nothing jumps afterwards.
                a.filteredY = t.y
                if dt > config.maxGap { a.speed = 0 }
                return []
            }
            let instant = abs(t.y - a.lastY) / dt
            a.speed += (instant - a.speed) * min(1, dt / 0.06)

            let before = a.filteredY
            if t.y - a.filteredY > config.backlash { a.filteredY = t.y - config.backlash }
            else if a.filteredY - t.y > config.backlash { a.filteredY = t.y + config.backlash }
            let moved = a.filteredY - before
            return moved == 0 ? [] : [.moved(dy: moved, speed: a.speed)]
        }
    }

    /// The tracked finger under a new id: a touch that was not there last frame,
    /// close to where ours was, soon enough after it vanished.
    private func returning(to last: (x: Double, y: Double)?, lostAt: Double?, in touches: [Touch], time: Double) -> Touch? {
        guard let last, time - (lostAt ?? time) <= config.stitch else { return nil }
        return touches
            .filter { !present.contains($0.id) && hypot($0.x - last.x, $0.y - last.y) <= config.stitchRadius }
            .min { hypot($0.x - last.x, $0.y - last.y) < hypot($1.x - last.x, $1.y - last.y) }
    }

    private func side(of t: Touch) -> Side? {
        if t.x <= config.zone { return .left }
        if t.x >= width - config.zone { return .right }
        return nil
    }
}
