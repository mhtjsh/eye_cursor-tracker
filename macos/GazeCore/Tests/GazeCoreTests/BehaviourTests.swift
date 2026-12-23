import simd
import XCTest
@testable import GazeCore

final class BehaviourTests: XCTestCase {
    /// The entire calibration a user goes through, with a simulated person who drifts, blinks and leaves the frame once.
    func testWholeCalibrationWithSimulatedPerson() throws {
        let c = CalibrationSession(size: Simulator.screen, seed: 5), fx = try FeatureExtractor()
        var sim = try Simulator(seed: 9), t = 0.0, sawWaiting = false
        while !c.isFinished, t < 200 {
            t += 1.0 / 30; c.tick(t)
            sawWaiting = sawWaiting || c.isWaitingForFace
            if t > 10, t < 13 { continue } // walked away
            var h = Simulator.Head()
            h.offset.x = Float(sin(t / 9)) * 1.2
            if c.phase == .moving { h.yaw = 0.15 * Float(sin(t * 1.7)); h.pitch = 0.08 * Float(cos(t * 1.3)); h.offset.z = 55 + 3 * Float(sin(t)) }
            c.add(fx.extract(sim.observe(c.display(at: t - 0.05).point, head: h, time: t)), isBlink: Int(t * 30) % 100 < 4, time: t)
        }
        XCTAssertTrue(c.isFinished); XCTAssertTrue(sawWaiting, "calibration must pause when the face disappears")
        XCTAssertLessThan(t, 85, "calibration should stay around a minute")
        let r = try c.train()
        print("simulated calibration: \(Int(t)) s, error \(r.error) pt, winner \(r.model.spec.family.rawValue)")
        XCTAssertEqual(r.checks.count, 8); XCTAssertLessThan(r.error, 80)
    }

    typealias P = SIMD2<Float>
    func input(_ now: Double, cursor: P = [100, 100], moves: UInt32 = 0, down: Bool = false, gaze: P? = [900, 600], head: P = .zero, closed: Bool = false) -> PointerBrain.Input {
        .init(now: now, cursor: cursor, moveCount: moves, buttonDown: down, gaze: gaze, gazeTime: now, gazeStable: true, head: head, eyesClosed: closed)
    }

    /// A little world with a cursor that obeys the brain.
    struct World {
        var b = PointerBrain(), t = 0.0, cursor: P = [100, 100], moves: UInt32 = 0, clicks: [P] = [], warps = 0
        mutating func run(_ secs: Double, gaze: P?, head: P = .zero, closed: Bool = false, jitter: Float = 0, hand: P? = nil) {
            for k in 0..<Int(secs * 60) {
                t += 1 / 60
                if let hand { cursor += hand; moves += 1 }
                let j = jitter * P(sin(Float(k) * 1.3), cos(Float(k) * 0.9))
                switch b.tick(.init(now: t, cursor: cursor, moveCount: moves, buttonDown: false, gaze: gaze.map { $0 + j }, gazeTime: t, gazeStable: true, head: head, eyesClosed: closed)) {
                case .move(let p), .jump(let p): cursor = p; warps += 1
                case .click(let p): clicks.append(p)
                default: break
                }
            }
        }
    }
    func following(dwell: Double? = nil) -> World { var w = World(); w.b.settings.mode = .follow; w.b.settings.dwellSeconds = dwell; w.b.settings.expectedError = 145; return w }

    func testPushTowardsGazeJumpsOncePerGesture() {
        var w = World(); w.run(1, gaze: [900, 600])
        XCTAssertEqual(w.cursor, [100, 100], "looking around alone must never move the cursor")
        w.run(0.1, gaze: [900, 600], hand: [4, 3]); XCTAssertEqual(w.warps, 1); XCTAssertLessThan(simd_distance(w.cursor, [900, 600]), 40)
        w.run(0.1, gaze: [200, 200], hand: [-4, -3]); XCTAssertEqual(w.warps, 1, "still the same gesture")
        w.run(1, gaze: [200, 200]); w.run(0.1, gaze: [200, 200], hand: [-4, -3]); XCTAssertEqual(w.warps, 2)
    }

    func testTappingNeverMovesTheCursorAway() {
        var w = World(); w.run(1, gaze: [900, 600])
        w.run(0.05, gaze: [900, 600], hand: [2, 1]) // the finger slides a few points during a tap
        XCTAssertEqual(w.warps, 0)
        w.run(1, gaze: [900, 600]); w.run(0.1, gaze: [900, 600], hand: [-4, -3])
        XCTAssertEqual(w.warps, 0, "pushing away from the gaze means the hand wants something else")
    }

    func testNoJumpWhenDraggingOrFaceLost() {
        var b = PointerBrain(); _ = b.tick(input(0))
        XCTAssertEqual(b.tick(input(2, moves: 2, down: true)), .none); XCTAssertEqual(b.tick(input(2.1, cursor: [150, 140], moves: 3, down: true)), .none)
        XCTAssertEqual(b.tick(input(3, moves: 4, gaze: nil)), .none)
    }

    func testHotkeyJumpsWithoutMoving() {
        var b = PointerBrain(); _ = b.tick(input(0)); b.requestJump(); XCTAssertEqual(b.tick(input(1.1)), .jump([900, 600]))
    }

    func testCursorIsPerfectlyStillWhileEyesRest() {
        var w = following(); w.run(1.5, gaze: [900, 600], jitter: 40)
        XCTAssertLessThan(simd_distance(w.cursor, [900, 600]), 60)
        let at = w.cursor, n = w.warps; w.run(3, gaze: [900, 600], head: [0.004, -0.004], jitter: 60)
        XCTAssertEqual(w.cursor, at); XCTAssertEqual(w.warps, n, "moving a resting cursor would interfere with real clicks")
        w.run(1.5, gaze: [300, 300]); XCTAssertLessThan(simd_distance(w.cursor, [300, 300]), 20, "and it must still follow a real look elsewhere")
    }

    func testHandCorrectionSticks() {
        var w = following(); w.run(1.5, gaze: [900, 600]); w.run(0.2, gaze: [900, 600], hand: [5, 0])
        let at = w.cursor; w.run(4, gaze: [900, 600], jitter: 40)
        XCTAssertEqual(w.cursor, at, "the cursor must wait where the hand put it, so the click lands")
        w.run(1.5, gaze: [300, 300]); XCTAssertLessThan(simd_distance(w.cursor, [300, 300]), 20)
    }

    func testHeadFineTunes() {
        var w = following(); w.run(1.5, gaze: [900, 600]); let at = w.cursor
        w.run(1, gaze: [900, 600], head: [0.05, 0]); let d = w.cursor - at // about 3 degrees to the right
        XCTAssertGreaterThan(d.x, 50); XCTAssertLessThan(d.x, 90); XCTAssertEqual(d.y, 0, accuracy: 3)
        w.b.settings.headTuning = false; w.run(1, gaze: [900, 600], head: [0.05, 0]); XCTAssertLessThan(simd_distance(w.cursor, at), 3)
    }

    func testDwellClicksOncePerRestAndAgainElsewhere() {
        var w = following(dwell: 0.8); w.run(5, gaze: [900, 600], jitter: 50)
        XCTAssertEqual(w.clicks.count, 1); XCTAssertLessThan(simd_distance(w.clicks[0], w.cursor), 3, "click where the cursor is shown")
        w.run(3, gaze: [300, 300], jitter: 50); XCTAssertEqual(w.clicks.count, 2)
    }

    func testClosedEyesFreezeEverything() {
        var w = following(dwell: 0.8); w.run(0.9, gaze: [900, 600]); let at = w.cursor
        w.run(1, gaze: [900, 900], head: [0.1, 0.1], closed: true); XCTAssertEqual(w.cursor, at); XCTAssertEqual(w.clicks.count, 0)
    }

    func testBlinkDetectorAdaptsToTheEyes() {
        var narrow = BlinkDetector(), t = 0.0 // someone whose resting score is already high
        for _ in 0..<90 { t += 1 / 30; XCTAssertFalse(narrow.update(0.38, time: t).closed) }
        for _ in 0..<15 { t += 1 / 30; XCTAssertTrue(narrow.update(0.72, time: t).closed) }
        t += 1 / 30; XCTAssertEqual(narrow.update(0.38, time: t).deliberate, true)
        for _ in 0..<4 { t += 1 / 30; _ = narrow.update(0.72, time: t) }
        t += 1 / 30; XCTAssertFalse(narrow.update(0.38, time: t).deliberate, "ordinary quick blinks never click")
    }
}
