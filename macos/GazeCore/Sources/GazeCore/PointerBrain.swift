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
        public var gaze: SIMD2<Float>?, gazeTime: TimeInterval, gazeStable: Bool, fixationStart: TimeInterval?
        public init(now: TimeInterval, cursor: SIMD2<Float>, moveCount: UInt32, buttonDown: Bool, gaze: SIMD2<Float>?, gazeTime: TimeInterval, gazeStable: Bool, fixationStart: TimeInterval?) {
            self.now = now; self.cursor = cursor; self.moveCount = moveCount; self.buttonDown = buttonDown
            self.gaze = gaze; self.gazeTime = gazeTime; self.gazeStable = gazeStable; self.fixationStart = fixationStart
        }
    }

    public var mode: Mode = .jump
    /// Jump mode: a nudge of the trackpad brings the cursor to where you look.
    public var jumpOnNudge = true
    public var dwellSeconds: Double?
    /// Expected error of the current calibration in points; small distances are left to the hand.
    public var expectedError: Float = 120

    private var lastMoveCount: UInt32?, lastHandMove: TimeInterval = -.infinity, glide: Glide?, lastTick: TimeInterval?
    private var clickedFixation: TimeInterval?, wantsJump = false
    public init() {}

    public var jumpDistance: Float { max(170, expectedError * 1.4) }
    static let idle = 0.25, yield = 1.2, fresh = 0.3

    public mutating func requestJump() { wantsJump = true }
    public mutating func reset() { let m = (mode, jumpOnNudge, dwellSeconds, expectedError); self = PointerBrain(); (mode, jumpOnNudge, dwellSeconds, expectedError) = m }

    public mutating func tick(_ i: Input) -> Action {
        let handMoved = lastMoveCount.map { $0 != i.moveCount } ?? false
        let gestureBegan = handMoved && i.now - lastHandMove > Self.idle
        lastMoveCount = i.moveCount
        if handMoved || i.buttonDown { lastHandMove = i.now; glide = nil }
        let dt = Float(min(max(i.now - (lastTick ?? i.now), 0), 0.05)); lastTick = i.now
        let forced = wantsJump; wantsJump = false
        guard let g = i.gaze, i.now - i.gazeTime < Self.fresh, !i.buttonDown else { glide = nil; return .none }

        if forced { glide = nil; return .jump(g) }
        switch mode {
        case .jump:
            return jumpOnNudge && gestureBegan && i.gazeStable && simd_distance(g, i.cursor) > jumpDistance ? .jump(g) : .none
        case .follow:
            guard i.now - lastHandMove > Self.yield else { return .none }
            if let d = dwellSeconds, let s = i.fixationStart, s > lastHandMove, clickedFixation != s, i.gazeStable {
                let p = (i.now - s - 0.3) / d
                if p >= 1 { clickedFixation = s; glide = nil; return .click(g) }
                if p > 0, simd_distance(i.cursor, g) < 25 { return .dwell(g, p) }
            }
            var gl = glide ?? Glide(at: i.cursor)
            let p = gl.step(to: g, dt: dt); glide = gl
            return simd_distance(p, i.cursor) > 1 ? .move(p) : .none
        }
    }
}
