import Foundation
import simd

/// Decides when the cursor may move. The rule above all others: the person's own hand always wins.
public struct PointerBrain: Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable { case jump, follow }
    public enum Action: Equatable, Sendable {
        case none
        case jump(SIMD2<Float>)
        case move(SIMD2<Float>)
        /// Hovering; progress 0…1 towards a dwell click.
        case dwell(SIMD2<Float>, Double)
        case click(SIMD2<Float>)
    }
    public struct Input: Sendable {
        public var now: TimeInterval, cursor: SIMD2<Float>
        /// Hardware mouse-move event counter. Cursor warps do not change it, so it only reflects the hand.
        public var moveCount: UInt32, buttonDown: Bool
        public var gaze: SIMD2<Float>?, gazeTime: TimeInterval, gazeStable: Bool
        /// Head direction in radians: x grows turning right, y grows looking down.
        public var head: SIMD2<Float>, eyesClosed: Bool
        public init(now: TimeInterval, cursor: SIMD2<Float>, moveCount: UInt32, buttonDown: Bool, gaze: SIMD2<Float>?, gazeTime: TimeInterval, gazeStable: Bool, head: SIMD2<Float> = .zero, eyesClosed: Bool = false) {
            self.now = now; self.cursor = cursor; self.moveCount = moveCount; self.buttonDown = buttonDown
            self.gaze = gaze; self.gazeTime = gazeTime; self.gazeStable = gazeStable; self.head = head; self.eyesClosed = eyesClosed
        }
    }

    public struct Settings: Sendable, Equatable {
        public var mode: Mode = .jump
        /// Jump mode: a nudge of the trackpad brings the cursor to where you look.
        public var jumpOnNudge = true
        /// Follow mode: once the eyes rest, small head movements fine-tune the cursor.
        public var headTuning = true
        public var dwellSeconds: Double?
        /// Expected error of the current calibration in points; small distances are left to the hand.
        public var expectedError: Float = 120
        public init() {}
    }
    public var settings = Settings()

    /// Follow mode is always in one of these states. The cursor only travels in `travelling`; in the others it is
    /// still, apart from deliberate head movement, so a click lands where the person sees the cursor.
    private enum Follow: Sendable {
        case travelling(since: TimeInterval)
        case resting(gaze: SIMD2<Float>, head: SIMD2<Float>, base: SIMD2<Float>)
        /// The hand put the cursor here. It stays until the eyes clearly go somewhere else.
        case held(gaze: SIMD2<Float>?)
    }
    private var follow = Follow.travelling(since: 0), glide: Glide?
    private var lastMoveCount: UInt32?, lastHandMove: TimeInterval = -.infinity, lastTick: TimeInterval?, wantsJump = false
    private var gestureOrigin: SIMD2<Float>?, gestureStart: TimeInterval = 0
    private var headSmooth: SIMD2<Float>?, headTime: TimeInterval = 0, headTrail: [(h: SIMD2<Float>, t: TimeInterval)] = []
    private var dwellAt: SIMD2<Float>?, dwellSince: TimeInterval = 0, dwellDone = false
    public init() {}

    static let idle = 0.25, fresh = 0.3
    /// Points per radian of head turn, and the turn that is ignored as natural sway (about half a degree).
    static let headGain: Float = 1700, headSlack: Float = 0.009
    public var jumpDistance: Float { max(170, settings.expectedError * 1.4) }
    var leaveDistance: Float { max(130, settings.expectedError * 1.2) }

    public mutating func requestJump() { wantsJump = true }
    /// Something else (a snapped or spoken click) placed the cursor: leave it there until the eyes move on.
    public mutating func hold(gaze: SIMD2<Float>?) { follow = .held(gaze: gaze); glide = nil; dwellAt = nil; dwellDone = false }
    public mutating func reset() { let s = settings; self = PointerBrain(); settings = s }

    public mutating func tick(_ i: Input) -> Action {
        let handMoved = lastMoveCount.map { $0 != i.moveCount } ?? false
        if handMoved && i.now - lastHandMove > Self.idle { gestureOrigin = i.cursor; gestureStart = i.now }
        lastMoveCount = i.moveCount
        if handMoved || i.buttonDown { lastHandMove = i.now }
        let dt = Float(min(max(i.now - (lastTick ?? i.now), 0), 0.05)); lastTick = i.now
        let forced = wantsJump; wantsJump = false
        trackHead(i)

        let seen = i.gaze != nil && i.now - i.gazeTime < Self.fresh
        if settings.mode == .follow, handMoved || i.buttonDown { follow = .held(gaze: seen ? i.gaze : nil); glide = nil; dwellAt = nil }
        guard let g = i.gaze, seen, !i.buttonDown, !i.eyesClosed else { glide = nil; dwellAt = nil; return .none }

        if forced { follow = .travelling(since: i.now); glide = nil; return .jump(g) }
        return settings.mode == .jump ? jump(i, g, handMoved) : followGaze(i, g, dt)
    }

    /// Jumps only on a real push of the pointer in roughly the direction of the gaze. The millimetre a finger
    /// slides while tapping must never pull the cursor off its target.
    private mutating func jump(_ i: Input, _ g: SIMD2<Float>, _ handMoved: Bool) -> Action {
        guard settings.jumpOnNudge, handMoved, let o = gestureOrigin, i.gazeStable else { return .none }
        if i.now - gestureStart > 0.5 { gestureOrigin = nil; return .none }
        let push = i.cursor - o, want = g - o
        guard simd_length(push) >= 12 else { return .none }
        gestureOrigin = nil // one decision per gesture
        guard simd_length(want) > jumpDistance, simd_dot(simd_normalize(push), simd_normalize(want)) > 0.35 else { return .none }
        return .jump(g)
    }

    private mutating func followGaze(_ i: Input, _ g: SIMD2<Float>, _ dt: Float) -> Action {
        switch follow {
        case .held(let from):
            guard let from else { follow = .held(gaze: g); return .none }
            if i.now - lastHandMove > 0.4, i.gazeStable, simd_distance(g, from) > leaveDistance { follow = .travelling(since: i.now) }
            return .none

        case .travelling(let since):
            var gl = glide ?? Glide(at: i.cursor)
            let p = gl.step(to: g, dt: dt); glide = gl
            // The head arrives a little after the eyes; wait for it so its swing isn't read as fine-tuning.
            if i.gazeStable, simd_distance(p, g) < 12, headIsStill || i.now - since > 1 {
                follow = .resting(gaze: g, head: headSmooth ?? i.head, base: p); glide = nil; dwellAt = nil
            }
            return simd_distance(p, i.cursor) > 1.5 ? .move(p) : .none

        case .resting(let from, let head, let base):
            var offset = SIMD2<Float>.zero
            if settings.headTuning, let h = headSmooth {
                let d = h - head, l = simd_length(d)
                if l > Self.headSlack { offset = d / l * min((l - Self.headSlack) * Self.headGain, 260) }
            }
            // Turning the head also disturbs the gaze estimate a little, so allow for that before letting go.
            if i.gazeStable, simd_distance(g, from) > leaveDistance + 0.5 * simd_length(offset) { follow = .travelling(since: i.now); dwellAt = nil; return .none }
            let p = base + offset
            if let c = dwell(at: p, now: i.now) { return c }
            return simd_distance(p, i.cursor) > 2.5 ? .move(p) : .none
        }
    }

    private mutating func dwell(at p: SIMD2<Float>, now: TimeInterval) -> Action? {
        guard let need = settings.dwellSeconds else { return nil }
        guard let at = dwellAt, simd_distance(p, at) < (dwellDone ? 45 : 20) else { dwellAt = p; dwellSince = now; dwellDone = false; return nil }
        if dwellDone { return nil }
        let f = (now - dwellSince - 0.25) / need
        if f >= 1 { dwellDone = true; return .click(p) }
        return f > 0 ? .dwell(p, f) : nil
    }

    private mutating func trackHead(_ i: Input) {
        guard i.gazeTime != headTime else { return }
        let k = 1 - Float(exp(-min(max(i.gazeTime - headTime, 0), 1) / 0.12)); headTime = i.gazeTime
        let h = headSmooth.map { $0 + k * (i.head - $0) } ?? i.head
        headSmooth = h; headTrail.append((h, i.gazeTime)); headTrail.removeAll { i.gazeTime - $0.t > 0.25 }
    }
    private var headIsStill: Bool {
        guard let a = headTrail.first, let b = headTrail.last, headTrail.count >= 4 else { return false }
        return simd_distance(a.h, b.h) < 0.01
    }
}
