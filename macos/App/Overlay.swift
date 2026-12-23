import AppKit
import SwiftUI

/// A tiny click-through window that travels with the cursor. Small on purpose: full-screen overlays cost GPU time.
@MainActor final class Overlay {
    private let side: CGFloat = 120
    private var panel: NSPanel?, ring = CAShapeLayer(), dot = CALayer(), wave = CAShapeLayer()

    private func window() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: side, height: side), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true; p.isReleasedWhenClosed = false
        p.level = .statusBar; p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityElement(false)
        let v = NSView(frame: p.contentLayoutRect); v.wantsLayer = true; p.contentView = v
        let c = CGPoint(x: side / 2, y: side / 2), accent = NSColor(named: "AccentColor")?.cgColor ?? NSColor.systemTeal.cgColor
        func circle(_ r: CGFloat) -> CGPath {
            let p = CGMutablePath(); p.addArc(center: .zero, radius: r, startAngle: .pi / 2, endAngle: -.pi * 1.5, clockwise: true); return p
        }
        for l in [ring, wave] { l.position = c; l.fillColor = nil; l.strokeColor = accent; l.opacity = 0; v.layer!.addSublayer(l) }
        ring.path = circle(20); ring.lineWidth = 4; ring.lineCap = .round
        wave.path = circle(24); wave.lineWidth = 3
        dot.frame = CGRect(x: c.x - 14, y: c.y - 14, width: 28, height: 28); dot.cornerRadius = 14; dot.backgroundColor = accent; dot.opacity = 0
        v.layer!.addSublayer(dot)
        panel = p
        return p
    }

    private func place(_ g: CGPoint) {
        let p = window(), h = NSScreen.screens.first?.frame.height ?? 0 // Quartz is top-left, AppKit bottom-left
        p.setFrameOrigin(NSPoint(x: g.x - side / 2, y: h - g.y - side / 2))
        if !p.isVisible { p.orderFrontRegardless() }
    }
    private func instantly(_ f: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); f(); CATransaction.commit() }

    /// Shows the eye where the cursor landed.
    func ripple(at g: CGPoint) {
        place(g); instantly { ring.opacity = 0 }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = reduce ? 1 : 2; s.toValue = reduce ? 1 : 0.5
        let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = 0.9; o.toValue = 0
        let a = CAAnimationGroup(); a.animations = [s, o]; a.duration = 0.35; a.timingFunction = .init(name: .easeOut)
        wave.add(a, forKey: "ripple")
    }
    func dwell(at g: CGPoint, progress: Double) { place(g); instantly { ring.opacity = 0.9; ring.strokeEnd = progress } }
    func endDwell() { if ring.opacity != 0 { instantly { ring.opacity = 0 } } }
    func gaze(at g: CGPoint) { place(g); if dot.opacity == 0 { instantly { dot.opacity = 0.3 } } }
    func hide() { instantly { dot.opacity = 0; ring.opacity = 0 }; panel?.orderOut(nil) }
}
