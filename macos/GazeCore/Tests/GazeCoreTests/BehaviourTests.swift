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

    func input(_ now: Double, cursor: SIMD2<Float> = [100, 100], moves: UInt32 = 0, down: Bool = false, gaze: SIMD2<Float>? = [900, 600], fix: Double? = 0) -> PointerBrain.Input {
        .init(now: now, cursor: cursor, moveCount: moves, buttonDown: down, gaze: gaze, gazeTime: now, gazeStable: true, fixationStart: fix)
    }

    func testNudgeJumpsOncePerGesture() {
        var b = PointerBrain()
        XCTAssertEqual(b.tick(input(0)), .none)
        XCTAssertEqual(b.tick(input(1)), .none, "looking around alone must never move the cursor")
        XCTAssertEqual(b.tick(input(1.02, moves: 1)), .jump([900, 600]))
        XCTAssertEqual(b.tick(input(1.04, moves: 2)), .none, "still the same gesture")
        XCTAssertEqual(b.tick(input(2, moves: 3)), .jump([900, 600]), "a new gesture after a rest")
    }

    func testNoJumpWhenCloseDraggingOrFaceLost() {
        var b = PointerBrain(); _ = b.tick(input(0))
        XCTAssertEqual(b.tick(input(1, cursor: [860, 560], moves: 1)), .none)
        XCTAssertEqual(b.tick(input(2, moves: 2, down: true)), .none)
        XCTAssertEqual(b.tick(input(3, moves: 3, gaze: nil)), .none)
    }

    func testHotkeyJumpsWithoutMoving() {
        var b = PointerBrain(); b.jumpOnNudge = false; _ = b.tick(input(0))
        XCTAssertEqual(b.tick(input(1, moves: 1)), .none)
        b.requestJump(); XCTAssertEqual(b.tick(input(1.1, moves: 1)), .jump([900, 600]))
    }

    func testFollowYieldsToHandThenReturns() {
        var b = PointerBrain(); b.mode = .follow
        _ = b.tick(input(0)); XCTAssertNotEqual(b.tick(input(0.016)), .none)
        XCTAssertEqual(b.tick(input(0.032, moves: 1)), .none)
        XCTAssertEqual(b.tick(input(1.0, moves: 1)), .none, "the hand keeps control for a moment")
        _ = b.tick(input(1.3, moves: 1)); XCTAssertNotEqual(b.tick(input(1.316, moves: 1)), .none)
    }

    func testDwellClicksOncePerFixation() {
        var b = PointerBrain(); b.mode = .follow; b.dwellSeconds = 0.8
        var clicks = 0, cur: SIMD2<Float> = [890, 600], t = 0.0
        for _ in 0..<300 { t += 1.0 / 60; switch b.tick(input(t, cursor: cur)) { case .click: clicks += 1; case .move(let p): cur = p; default: break } }
        XCTAssertEqual(clicks, 1)
    }
}
