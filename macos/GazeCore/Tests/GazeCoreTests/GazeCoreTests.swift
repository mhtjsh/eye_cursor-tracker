import ImageIO
import simd
import XCTest
@testable import GazeCore

final class GazeCoreTests: XCTestCase {
    func fixture(_ n: String) -> URL { Bundle.module.resourceURL!.appendingPathComponent("Fixtures/\(n)") }

    /// The Swift + Core ML pipeline must agree with Google's reference implementation on a real photo.
    func testMatchesMediaPipeReference() throws {
        struct Ref: Decodable { var landmarks: [[Float]]; var blendshapes: [String: Float] }
        let ref = try JSONDecoder().decode(Ref.self, from: Data(contentsOf: fixture("astronaut_reference.json")))
        let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(fixture("astronaut.png") as CFURL, nil)!, 0, nil)!
        let t = try FaceTracker(), pb = PixelBuffers.camera(from: img)!
        var o: FaceObservation?
        for i in 0..<5 { o = try t.process(pb, time: Double(i)) }
        let got = try XCTUnwrap(o)
        let e = zip(got.landmarks, ref.landmarks).map { hypot($0.x - $1[0], $0.y - $1[1]) }
        let face = simd_distance(got.landmarks[234], got.landmarks[454])
        print("landmark error: mean \(e.reduce(0, +) / 478) px on a \(face) px wide face; iris \(e[468]) / \(e[473])")
        XCTAssertLessThan(e.reduce(0, +) / 478 / face, 0.02)
        XCTAssertLessThan(max(e[468], e[473]) / face, 0.02)
        XCTAssertEqual(got.blendshapes[9], ref.blendshapes["eyeBlinkLeft"]!, accuracy: 0.15)
        XCTAssertEqual(got.blendshapes[17], ref.blendshapes["eyeLookUpLeft"]!, accuracy: 0.15)
    }

    func testNoFaceReturnsNil() throws {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &pb)
        XCTAssertNil(try FaceTracker().process(pb!, time: 0))
    }

    func testHeadPoseIsRecovered() throws {
        var sim = try Simulator(); sim.landmarkNoise = 0
        let fx = try FeatureExtractor()
        for (yaw, pitch) in [(0.0, 0.0), (0.3, 0.0), (0.0, -0.25), (-0.25, 0.2)] as [(Float, Float)] {
            var h = Simulator.Head(); h.yaw = yaw; h.pitch = pitch
            let p = fx.pose(sim.observe([700, 400], head: h, time: 0).landmarks)
            let want = simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: pitch, axis: [1, 0, 0])
            XCTAssertLessThan(2 * acos(min(abs(simd_dot(p.r.vector, want.vector)), 1)), 0.02, "yaw \(yaw) pitch \(pitch)")
            XCTAssertEqual(p.s, 1450 / 55, accuracy: 0.3)
        }
    }

    func session(_ seed: UInt64, dots: Int, frames: Int, first: Int = 0) throws -> [LabeledSample] {
        var sim = try Simulator(seed: seed); let fx = try FeatureExtractor()
        return (0..<dots).flatMap { g -> [LabeledSample] in
            let t = SIMD2(sim.uniform(60...1410), sim.uniform(60...900))
            var h = Simulator.Head(); h.yaw = sim.uniform(-0.12...0.12); h.pitch = sim.uniform(-0.08...0.08); h.offset.x = sim.uniform(-3...3)
            return (0..<frames).map { LabeledSample(sample: fx.extract(sim.observe(t, head: h, time: Double($0) / 30)), target: t, group: first + g) }
        }
    }

    func testPersonalModelLearnsAndSurvivesSaving() throws {
        let m = try PersonalModel.train(session(3, dots: 26, frames: 12))
        let test = try session(4, dots: 20, frames: 5, first: 100)
        let err = test.map { simd_distance(m.predict($0.sample), $0.target) }.sorted()
        XCTAssertLessThan(err[err.count / 2], 90)
        let best = m.contest.map(\.medianError).min()!
        XCTAssertEqual(m.contest.first { $0.family == m.spec.family.rawValue }!.medianError, best, "the contest winner must be the one used")
        let copy = try PropertyListDecoder().decode(PersonalModel.self, from: PropertyListEncoder().encode(m))
        XCTAssertEqual(copy.predict(test[0].sample), m.predict(test[0].sample))
    }

    func testTooLittleDataIsRefused() throws {
        XCTAssertThrowsError(try PersonalModel.train(session(1, dots: 4, frames: 10)))
    }

    func testClickLearnerFixesDriftAndIgnoresOutliers() {
        var l = ClickLearner()
        for i in 0..<12 { let raw = SIMD2<Float>(Float(100 + i * 90), 400); l.learn(raw: raw, clicked: raw + [70, -40], time: Double(i), tolerance: 300) }
        XCTAssertLessThan(simd_distance(l.correct([600, 420], time: 12), [670, 380]), 25)
        XCTAssertFalse(l.learn(raw: [100, 100], clicked: [1200, 800], time: 13, tolerance: 300))
        XCTAssertLessThan(simd_distance(l.correct([600, 420], time: 1e6), [600, 420]), 1, "old corrections must fade")
    }

    func testRecentringFixesANewPosture() {
        var l = ClickLearner(); l.learn(raw: [500, 500], clicked: [480, 500], time: 0, tolerance: 300)
        l.recenter(raw: [900, 700], target: [735, 478])
        XCTAssertLessThan(simd_distance(l.correct([1100, 800], time: 1), [935, 578]), 1)
        for i in 0..<12 { l.learn(raw: [1100, 800], clicked: [965, 578], time: Double(i), tolerance: 300) }
        XCTAssertLessThan(simd_distance(l.correct([1100, 800], time: 12), [965, 578]), 12, "clicks refine on top of it")
    }

    func testFixationFilterHoldsStillThenJumps() {
        var f = FixationFilter(jump: 140), t = 0.0
        for i in 0..<15 { t += 1 / 30; _ = f.add([500 + (i % 2 == 0 ? 30 : -30), 300], time: t) }
        XCTAssertLessThan(simd_distance(f.point!, [500, 300]), 12)
        t += 1 / 30; XCTAssertLessThan(simd_distance(f.add([1200, 700], time: t), [500, 300]), 12, "a single outlier must not move the cursor")
        for _ in 0..<2 { t += 1 / 30; _ = f.add([1200, 700], time: t) }
        XCTAssertLessThan(simd_distance(f.point!, [1200, 700]), 5)
    }

    func testGlideArrivesWithoutOvershoot() {
        var g = Glide(at: .zero), top: Float = 0
        for _ in 0..<60 { top = max(top, g.step(to: [100, 0], dt: 1 / 60).x) }
        XCTAssertEqual(g.position.x, 100, accuracy: 0.5); XCTAssertLessThan(top, 100.5)
    }
}
