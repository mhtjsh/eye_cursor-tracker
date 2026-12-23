import Foundation
import simd

/// Learns from ordinary clicks. People look at what they click, so every click says where the eyes
/// really were; the difference to the prediction is blended in near that spot.
public struct ClickLearner: Codable, Sendable {
    struct Residual: Codable, Sendable { var at: SIMD2<Float>, delta: SIMD2<Float>, time: TimeInterval }
    private var items: [Residual] = []
    /// Whole-screen shift measured by looking at one dot; corrects for sitting differently than during calibration.
    private var offset: SIMD2<Float>?
    public private(set) var accepted = 0
    public init() {}
    public var isEmpty: Bool { items.isEmpty }

    /// The person looked at `target` while the model said `raw`. Older corrections belonged to the old posture.
    public mutating func recenter(raw: SIMD2<Float>, target: SIMD2<Float>) { offset = target - raw; items = [] }

    /// `raw` is the uncorrected prediction. Returns false if the click clearly wasn't where the person looked.
    @discardableResult
    public mutating func learn(raw: SIMD2<Float>, clicked: SIMD2<Float>, time: TimeInterval, tolerance: Float) -> Bool {
        guard simd_distance(correct(raw, time: time), clicked) < tolerance else { return false }
        let r = raw + (offset ?? .zero)
        items.append(.init(at: r, delta: clicked - r, time: time))
        if items.count > 80 { items.removeFirst(items.count - 80) }
        accepted += 1
        return true
    }

    public func correct(_ raw: SIMD2<Float>, time: TimeInterval) -> SIMD2<Float> {
        let p = raw + (offset ?? .zero)
        var num = SIMD2<Float>.zero, den: Float = 3 // shrinks towards "no correction" until several clicks agree
        for r in items {
            let near = exp(-simd_distance_squared(p, r.at) / (2 * 320 * 320))
            let w = (0.25 + near) * Float(exp(-max(time - r.time, 0) / 5400)) // forget over ~1.5 h: posture changes
            num += w * r.delta; den += w
        }
        return p + num / den
    }
}

/// Turns jittery per-frame estimates into the way eyes really move: hold still, then jump.
public struct FixationFilter: Sendable {
    public var jump: Float
    private var window: [(p: SIMD2<Float>, t: TimeInterval)] = [], pending: [(p: SIMD2<Float>, t: TimeInterval)] = []
    public private(set) var point: SIMD2<Float>?
    public init(jump: Float = 140) { self.jump = jump }
    public var isStable: Bool { window.count >= 4 }

    public mutating func reset() { window = []; pending = []; point = nil }

    public mutating func add(_ p: SIMD2<Float>, time: TimeInterval) -> SIMD2<Float> {
        if let c = point, simd_distance(p, c) > jump {
            pending.append((p, time))
            // One outlier is noise; two that agree with each other are a real eye movement.
            if pending.count >= 2, simd_distance(pending[pending.count - 2].p, p) < jump {
                window = Array(pending.suffix(2)); pending = []
            } else { return c }
        } else {
            pending = []
            window.append((p, time))
        }
        window.removeAll { time - $0.t > 0.6 }
        if window.isEmpty { window = [(p, time)] }
        let xs = window.map(\.p.x).sorted(), ys = window.map(\.p.y).sorted(), trim = window.count / 4
        func mid(_ v: [Float]) -> Float { let s = v[trim..<(v.count - trim)]; return s.reduce(0, +) / Float(s.count) }
        let r = SIMD2(mid(xs), mid(ys))
        point = r
        return r
    }
}

/// Critically damped spring: smooth on-screen motion with no overshoot, independent of camera rate.
public struct Glide: Sendable {
    public private(set) var position: SIMD2<Float>, velocity = SIMD2<Float>.zero
    public var response: Float = 0.12
    public init(at p: SIMD2<Float>) { position = p }
    public mutating func step(to target: SIMD2<Float>, dt: Float) -> SIMD2<Float> {
        let w = 2 / response, x = w * dt, e = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)
        let d = position - target, tmp = (velocity + w * d) * dt
        velocity = (velocity - w * tmp) * e
        position = target + (d + tmp) * e
        return position
    }
}

/// Tells a deliberate slow blink from an ordinary one, relative to how open this person's eyes normally look.
public struct BlinkDetector: Sendable {
    private var open: Float?, since: TimeInterval?
    public init() {}
    public mutating func update(_ score: Float, time: TimeInterval) -> (closed: Bool, deliberate: Bool) {
        let base = open ?? min(score, 0.4), closed = score > min(max(base + 0.2, 0.35), 0.6)
        if closed { if since == nil { since = time }; return (true, false) }
        open = base + 0.03 * (score - base)
        defer { since = nil }
        return (false, since.map { (0.3...1.2).contains(time - $0) } ?? false)
    }
}
