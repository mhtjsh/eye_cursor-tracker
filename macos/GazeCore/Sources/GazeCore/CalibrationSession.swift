import Foundation
import simd

/// Drives the one-minute calibration. Pure logic: feed it time and frames, draw what it says.
/// Used from the main thread while recording, then handed to one background thread for training.
public final class CalibrationSession: @unchecked Sendable {
    public enum Phase: Int, Sendable { case still, moving, check }
    public struct Dot: Sendable { public var point: SIMD2<Float>, phase: Phase }
    public struct Result: Sendable {
        public struct Check: Sendable { public var target: SIMD2<Float>, predicted: SIMD2<Float> }
        public var model: PersonalModel
        public var checks: [Check]
        /// Median distance between where the person looked and where the model said, on dots never used for training.
        public var error: Float
    }

    public let dots: [Dot], size: SIMD2<Float>
    public private(set) var index = 0
    public private(set) var isWaitingForFace = false
    private var samples: [[GazeSample]]
    private var dotStart: TimeInterval?, collecting: TimeInterval = 0, lastTick: TimeInterval?, lastFace: TimeInterval = -.infinity

    static let glide = 0.35, settle = 0.45
    static func hold(_ p: Phase) -> TimeInterval { switch p { case .still: 0.85; case .moving: 1.9; case .check: 0.8 } }

    public init(size: SIMD2<Float>, seed: UInt64 = .random(in: 0..<UInt64.max)) {
        self.size = size
        var rng = SplitMix(seed: seed)
        func grid(_ c: Int, _ r: Int, _ inset: Float, _ jitter: Float, _ phase: Phase) -> [Dot] {
            let all = (0..<r).flatMap { y in (0..<c).map { x -> Dot in
                let u = inset + (1 - 2 * inset) * Float(x) / Float(c - 1) + Float.random(in: -jitter...jitter, using: &rng)
                let v = inset + (1 - 2 * inset) * Float(y) / Float(r - 1) + Float.random(in: -jitter...jitter, using: &rng)
                return Dot(point: SIMD2(min(max(u, 0.03), 0.97), min(max(v, 0.04), 0.96)) * size, phase: phase)
            } }
            return all.shuffled(using: &rng)
        }
        dots = grid(5, 4, 0.04, 0.015, .still) + grid(5, 2, 0.14, 0.05, .moving) + grid(4, 2, 0.2, 0.06, .check)
        samples = Array(repeating: [], count: dots.count)
    }

    public var isFinished: Bool { index >= dots.count }
    public var progress: Double { Double(index) / Double(dots.count) }
    public var phase: Phase { dots[min(index, dots.count - 1)].phase }

    /// Where to draw the dot now, and how far its ring has closed (0…1).
    public func display(at now: TimeInterval) -> (point: SIMD2<Float>, ring: Double) {
        guard !isFinished else { return (dots.last!.point, 1) }
        let d = dots[index], from = index == 0 ? size / 2 : dots[index - 1].point
        let t = min(max((now - (dotStart ?? now)) / Self.glide, 0), 1), e = Float(t * t * (3 - 2 * t))
        return (from + (d.point - from) * e, min(collecting / Self.hold(d.phase), 1))
    }

    /// Call once per display refresh. The timer only runs while the eyes are visible.
    public func tick(_ now: TimeInterval) {
        guard !isFinished else { return }
        let start = dotStart ?? now, dt = min(now - (lastTick ?? now), 0.1)
        dotStart = start; lastTick = now
        guard now - start > Self.glide + Self.settle else { return }
        isWaitingForFace = now - lastFace > 0.4
        if !isWaitingForFace { collecting += dt }
        if collecting >= Self.hold(dots[index].phase), samples[index].count >= 8 {
            index += 1; dotStart = now; collecting = 0
        }
    }

    public func add(_ s: GazeSample, isBlink: Bool, time now: TimeInterval) {
        lastFace = now
        guard !isFinished, !isBlink, let start = dotStart, now - start > Self.glide + Self.settle else { return }
        samples[index].append(s)
    }

    /// Slow-ish (a fraction of a second): call off the main thread, after `isFinished`.
    public func train() throws -> Result {
        func labeled(_ keep: (Phase) -> Bool) -> [LabeledSample] {
            dots.indices.filter { keep(dots[$0].phase) }.flatMap { i in samples[i].map { LabeledSample(sample: $0, target: dots[i].point, group: i) } }
        }
        let trial = try PersonalModel.train(labeled { $0 != .check })
        let checks = dots.indices.filter { dots[$0].phase == .check && !samples[$0].isEmpty }.map { i -> Result.Check in
            let p = samples[i].map(trial.predict)
            return .init(target: dots[i].point, predicted: SIMD2(p.map(\.x).sorted()[p.count / 2], p.map(\.y).sorted()[p.count / 2]))
        }
        guard !checks.isEmpty else { throw GazeError.notEnoughData("The final check didn't see your eyes. Please try again.") }
        let e = checks.map { simd_distance($0.target, $0.predicted) }.sorted()
        // The score above is from unseen dots. The model that ships to the user then also learns from them.
        return Result(model: try PersonalModel.train(labeled { _ in true }), checks: checks, error: (e[(e.count - 1) / 2] + e[e.count / 2]) / 2)
    }
}
