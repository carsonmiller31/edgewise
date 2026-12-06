import XCTest
@testable import EdgewiseCore

/// Plays finger paths at 100 Hz into a recognizer for a 156 x 96 mm pad.
private struct Pad {
    var r = EdgeRecognizer(width: 156, height: 96)
    var time = 10.0
    var events: [EdgeEvent] = []
    var conditions = Conditions()

    mutating func frame(_ touches: [Touch]) {
        events += r.process(touches, time: time, conditions: conditions)
        time += 0.01
    }
    /// Slide one finger from a to b over `seconds`.
    mutating func slide(id: Int32 = 1, from a: (Double, Double), to b: (Double, Double), seconds: Double,
                        size: Double = 1, major: Double = 9, with others: [Touch] = []) {
        let n = max(1, Int((seconds * 100).rounded()))
        for i in 0...n {
            let k = Double(i) / Double(n)
            frame([Touch(id: id, x: a.0 + (b.0 - a.0) * k, y: a.1 + (b.1 - a.1) * k, size: size, major: major)] + others)
        }
    }
    /// Finger off: empty frames until the flicker grace has passed.
    mutating func lift() { for _ in 0..<10 { frame([]) } }

    var began: Side? { events.compactMap { if case .began(let s) = $0 { s } else { nil } }.first }
    var travel: Double { events.reduce(0) { if case .moved(let dy, _) = $1 { $0 + dy } else { $0 } } }
    var rejection: Rejection? { events.compactMap { if case .disarmed(let r) = $0 { r } else { nil } }.first }
    var ended: Bool { events.contains { if case .ended = $0 { true } else { false } } }
}

final class EdgeRecognizerTests: XCTestCase {
    func testRightEdgeSwipeUp() {
        var pad = Pad()
        pad.slide(from: (152, 20), to: (152, 70), seconds: 0.5)
        pad.lift()
        XCTAssertEqual(pad.events.first, .armed(.right))
        XCTAssertEqual(pad.began, .right)
        XCTAssertEqual(pad.travel, 50 - 4.5, accuracy: 2.5)   // the slop is spent claiming the swipe
        XCTAssertTrue(pad.ended)
    }

    func testLeftEdgeSwipeDown() {
        var pad = Pad()
        pad.slide(from: (3, 80), to: (4, 30), seconds: 0.4)
        pad.lift()
        XCTAssertEqual(pad.began, .left)
        XCTAssertLessThan(pad.travel, -40)
    }

    func testMiddleOfPadIsIgnored() {
        var pad = Pad()
        pad.slide(from: (78, 20), to: (78, 80), seconds: 0.4)
        pad.lift()
        XCTAssertTrue(pad.events.isEmpty)
    }

    func testSlidingIntoTheEdgeIsIgnored() {
        var pad = Pad()
        pad.slide(from: (100, 40), to: (153, 40), seconds: 0.3)
        pad.slide(from: (153, 40), to: (153, 90), seconds: 0.3)
        pad.lift()
        XCTAssertTrue(pad.events.isEmpty)
    }

    func testTapOnEdgeDoesNothing() {
        var pad = Pad()
        pad.slide(from: (153, 40), to: (153, 40.5), seconds: 0.08)
        pad.lift()
        XCTAssertNil(pad.began)
        XCTAssertEqual(pad.rejection, .tap)
    }

    func testMovingInwardFromEdgeIsCursorMovement() {
        var pad = Pad()
        pad.slide(from: (153, 40), to: (120, 44), seconds: 0.25)
        pad.slide(from: (120, 44), to: (120, 90), seconds: 0.3)   // vertical later still doesn't count
        pad.lift()
        XCTAssertNil(pad.began)
        XCTAssertNotNil(pad.rejection)
    }

    func testDiagonalFromEdgeIsRejected() {
        var pad = Pad()
        pad.slide(from: (152, 30), to: (140, 42), seconds: 0.15)
        pad.lift()
        XCTAssertNil(pad.began)
    }

    func testSecondFingerCancels() {
        var pad = Pad()
        pad.frame([Touch(id: 1, x: 152, y: 30)])
        pad.frame([Touch(id: 1, x: 152, y: 31)])
        // Two-finger scroll: the other finger lands 20 ms later.
        for i in 0..<40 {
            let y = 31 + Double(i)
            pad.frame([Touch(id: 1, x: 152, y: y), Touch(id: 2, x: 130, y: y)])
        }
        pad.lift()
        XCTAssertNil(pad.began)
        XCTAssertEqual(pad.rejection, .secondFinger)
    }

    func testFastFlickWaitsForSecondFinger() {
        var pad = Pad()
        // 6 mm in 20 ms, then the second finger of a scroll arrives at 30 ms.
        pad.frame([Touch(id: 1, x: 152, y: 30)])
        pad.frame([Touch(id: 1, x: 152, y: 33)])
        pad.frame([Touch(id: 1, x: 152, y: 36)])
        pad.frame([Touch(id: 1, x: 152, y: 39), Touch(id: 2, x: 130, y: 39)])
        pad.lift()
        XCTAssertNil(pad.began)
    }

    func testLandingBesideAnotherFingerIsIgnored() {
        var pad = Pad()
        let resting = Touch(id: 9, x: 70, y: 10)
        pad.frame([resting])
        pad.slide(id: 1, from: (152, 20), to: (152, 70), seconds: 0.4, with: [resting])
        pad.lift()
        XCTAssertTrue(pad.events.isEmpty)
    }

    func testTypingBlocksTheEdge() {
        var pad = Pad()
        pad.conditions.keyIdle = 0.1
        pad.slide(from: (152, 20), to: (152, 70), seconds: 0.4)
        pad.lift()
        XCTAssertNil(pad.began)
        XCTAssertEqual(pad.rejection, .typing)
    }

    func testClickDragBlocksTheEdge() {
        var pad = Pad()
        pad.conditions.buttonDown = true
        pad.slide(from: (152, 20), to: (152, 70), seconds: 0.4)
        XCTAssertNil(pad.began)
        XCTAssertEqual(pad.rejection, .button)
    }

    func testPalmIsRejected() {
        var pad = Pad()
        pad.slide(from: (152, 70), to: (152, 85), seconds: 0.3, major: 26)
        XCTAssertNil(pad.began)
        XCTAssertEqual(pad.rejection, .palm)
    }

    func testSlowDriftNeverClaims() {
        var pad = Pad()
        pad.slide(from: (152, 40), to: (152, 47), seconds: 1.3)   // 5 mm/s resting hand
        pad.slide(from: (152, 47), to: (152, 80), seconds: 0.4)   // too late: it rested too long
        pad.lift()
        XCTAssertNil(pad.began)
        XCTAssertEqual(pad.rejection, .timeout)
    }

    func testPauseThenSwipeWithinPatienceWorks() {
        var pad = Pad()
        pad.slide(from: (152, 40), to: (152, 40.3), seconds: 0.5)
        pad.slide(from: (152, 40.3), to: (152, 70), seconds: 0.3)
        XCTAssertEqual(pad.began, .right)
    }

    func testActiveSwipeSurvivesWanderingAndExtraFingers() {
        var pad = Pad()
        pad.slide(from: (152, 10), to: (152, 30), seconds: 0.2)
        XCTAssertEqual(pad.began, .right)
        pad.slide(from: (152, 30), to: (120, 60), seconds: 0.3)                                  // far out of the strip
        pad.slide(from: (120, 60), to: (120, 80), seconds: 0.2, with: [Touch(id: 2, x: 40, y: 20)])
        XCTAssertFalse(pad.ended)
        XCTAssertEqual(pad.travel, 70 - 4.5, accuracy: 2)
        pad.lift()
        XCTAssertTrue(pad.ended)
    }

    func testStillFingerProducesNoMovement() {
        var pad = Pad()
        pad.slide(from: (152, 10), to: (152, 30), seconds: 0.2)
        func jitter(_ i: Int) { pad.frame([Touch(id: 1, x: 152, y: 30 + (i % 2 == 0 ? 0.1 : -0.1))]) }
        jitter(0); jitter(1)   // the dead band settles
        let before = pad.travel
        for i in 2..<100 { jitter(i) }   // 1 s of sensor jitter
        XCTAssertEqual(pad.travel, before, accuracy: 0.001)
    }

    func testLiftOffWobbleIsIgnored() {
        var pad = Pad()
        pad.slide(from: (152, 10), to: (152, 40), seconds: 0.3)
        for _ in 0..<30 { pad.frame([Touch(id: 1, x: 152, y: 40)]) }
        let before = pad.travel
        // The contact shrinks and its centre slides 2 mm as the finger peels off.
        pad.frame([Touch(id: 1, x: 152, y: 41, size: 0.5)])
        pad.frame([Touch(id: 1, x: 152, y: 42, size: 0.25)])
        pad.lift()
        XCTAssertEqual(pad.travel, before, accuracy: 0.001)
        XCTAssertEqual(pad.events.last, .ended(slow: true))
    }

    func testFlickEndsFast() {
        var pad = Pad()
        pad.slide(from: (152, 10), to: (152, 80), seconds: 0.25)
        pad.lift()
        XCTAssertEqual(pad.events.last, .ended(slow: false))
    }

    func testNewSwipeNeedsALift() {
        var pad = Pad()
        pad.slide(from: (152, 40), to: (120, 44), seconds: 0.25)   // rejected
        pad.slide(from: (120, 44), to: (153, 44), seconds: 0.25)   // back to the edge, same touch
        pad.slide(from: (153, 44), to: (153, 90), seconds: 0.3)
        XCTAssertNil(pad.began)
        pad.lift()
        pad.slide(id: 2, from: (153, 30), to: (153, 70), seconds: 0.3)
        XCTAssertEqual(pad.began, .right)
    }

    // MARK: Contact flicker at the very edge (seen on the owner's trackpad, 2026-12-05)

    func testFlickerWhileArmedStillClaims() {
        var pad = Pad()
        pad.frame([Touch(id: 1, x: 156, y: 64)])
        pad.frame([Touch(id: 1, x: 156, y: 63)])
        pad.frame([])                                              // the contact drops for a frame
        pad.slide(id: 2, from: (156, 61), to: (156, 30), seconds: 0.3)   // and returns as a new touch
        XCTAssertEqual(pad.began, .right)
        XCTAssertNil(pad.rejection)
    }

    func testFlickerDuringSwipeDoesNotEndIt() {
        var pad = Pad()
        pad.slide(id: 1, from: (156, 10), to: (156, 30), seconds: 0.2)
        pad.frame([])
        pad.slide(id: 2, from: (156, 31), to: (156, 50), seconds: 0.2)
        pad.frame([Touch(id: 3, x: 156, y: 51)])                   // swapped within a single frame
        pad.slide(id: 3, from: (156, 52), to: (156, 70), seconds: 0.2)
        XCTAssertFalse(pad.ended)
        XCTAssertEqual(pad.travel, 60 - 4.5, accuracy: 2.5)
        pad.lift()
        XCTAssertTrue(pad.ended)
    }

    func testLiftIsNoticedAfterTheGrace() {
        var pad = Pad()
        pad.slide(from: (156, 10), to: (156, 40), seconds: 0.3)
        pad.frame([])
        XCTAssertFalse(pad.ended)
        XCTAssertNotNil(pad.r.pendingDeadline)
        pad.time += 0.1
        pad.frame([])
        XCTAssertTrue(pad.ended)
        XCTAssertNil(pad.r.pendingDeadline)
    }

    func testAFarAwayTouchIsNotTheSameFinger() {
        var pad = Pad()
        pad.slide(from: (156, 10), to: (156, 40), seconds: 0.3)
        pad.frame([])
        pad.slide(id: 2, from: (156, 80), to: (156, 60), seconds: 0.3)   // 40 mm away: a different finger
        XCTAssertTrue(pad.ended)
    }

    func testLandingSettleIsNotDrift() {
        var pad = Pad()
        pad.frame([Touch(id: 1, x: 155.5, y: 62)])
        pad.frame([Touch(id: 1, x: 149.5, y: 62)])                 // the centre jumps as the finger flattens
        pad.slide(from: (149.5, 62), to: (149.5, 30), seconds: 0.3)
        XCTAssertEqual(pad.began, .right)
    }
}

final class LevelGlideTests: XCTestCase {
    let glide: LevelGlide = {
        var g = LevelGlide()
        g.steps = 16; g.majorEvery = 4; g.slowGain = 0.5
        return g
    }()

    func testDefaultsAreFine() {
        let fine = LevelGlide()
        var v = 0.0, ticks = 0, majors = 0
        for _ in 0..<800 {
            let s = fine.apply(value: v, dy: 0.25, speed: 60)
            ticks += s.ticks; if s.major { majors += 1 }; v = s.value
        }
        XCTAssertEqual(v, 1)
        XCTAssertEqual(ticks, 63)     // a detent every 1.6%
        XCTAssertEqual(majors, 7)     // a firmer one at each eighth
        XCTAssertEqual(fine.apply(value: 0.5, dy: 1, speed: 5).value - 0.5, 1.0 / 70 * 0.4, accuracy: 1e-9)
    }

    func testSlowIsFinerThanFast() {
        let slow = glide.apply(value: 0.5, dy: 10, speed: 8).value - 0.5
        let fast = glide.apply(value: 0.5, dy: 10, speed: 300).value - 0.5
        XCTAssertEqual(slow, 10.0 / 70 * 0.5, accuracy: 1e-9)
        XCTAssertEqual(fast, 10.0 / 70 * 1.6, accuracy: 1e-9)
    }

    func testGainIsMonotonic() {
        var last = 0.0
        for speed in stride(from: 1.0, through: 400, by: 7) {
            let g = glide.gain(speed: speed)
            XCTAssertGreaterThanOrEqual(g, last)
            last = g
        }
    }

    func testOneQuickSwipeCoversTheRange() {
        var v = 0.0
        for _ in 0..<60 { v = glide.apply(value: v, dy: 1, speed: 120).value }   // 60 mm at 120 mm/s
        XCTAssertEqual(v, 1)
    }

    func testTicksAndLimit() {
        XCTAssertEqual(glide.apply(value: 0.49, dy: 2, speed: 50).ticks, 1)
        XCTAssertEqual(glide.apply(value: 0.51, dy: -2, speed: 50).ticks, 1)
        XCTAssertEqual(glide.apply(value: 0.51, dy: 0.5, speed: 50).ticks, 0)
        let top = glide.apply(value: 0.99, dy: 30, speed: 50)
        XCTAssertEqual(top.value, 1)
        XCTAssertTrue(top.hitLimit)
        XCTAssertEqual(top.ticks, 0)
        let again = glide.apply(value: 1, dy: 30, speed: 50)
        XCTAssertFalse(again.hitLimit)
        XCTAssertLessThan(glide.apply(value: 1, dy: -1, speed: 50).value, 1)   // reversing answers at once
    }

    func testTicksAcrossTheWholeRange() {
        var v = 0.0, ticks = 0
        for _ in 0..<400 {
            let s = glide.apply(value: v, dy: 0.5, speed: 60)
            ticks += s.ticks; v = s.value
        }
        XCTAssertEqual(v, 1)
        XCTAssertEqual(ticks, 15)
    }
}
