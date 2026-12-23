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

/// On-screen feedback: the outline of what a click would hit, number labels, the spoken-command caption, and the re-centring dot.
@MainActor final class Signs {
    private var outline: NSPanel?, labels: NSPanel?, caption: NSPanel?, dot: NSPanel?, captionTimer: Timer?

    private static func panel(_ level: NSWindow.Level = .statusBar) -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true; p.isReleasedWhenClosed = false; p.level = level
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]; p.setAccessibilityElement(false)
        return p
    }
    /// Quartz (top-left) to AppKit (bottom-left).
    private static func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - r.maxY, width: r.width, height: r.height) }
    private static var accent: NSColor { NSColor(named: "AccentColor") ?? .systemTeal }

    func outline(_ r: CGRect?) {
        guard let r else { outline?.orderOut(nil); return }
        if outline == nil { let p = Self.panel(), v = NSView(); v.wantsLayer = true; v.layer!.borderWidth = 3; v.layer!.cornerRadius = 7; v.layer!.borderColor = Self.accent.cgColor; p.contentView = v; outline = p }
        outline!.setFrame(Self.flip(r.insetBy(dx: -4, dy: -4)), display: true); outline!.orderFrontRegardless()
    }

    func number(_ frames: [CGRect], on screen: CGRect) {
        labels?.orderOut(nil); labels = nil
        guard !frames.isEmpty else { return }
        let p = Self.panel(.popUpMenu), v = NSView(frame: CGRect(origin: .zero, size: screen.size))
        for (i, f) in frames.enumerated() {
            let t = NSTextField(labelWithString: "\(i + 1)"); t.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold); t.textColor = .black; t.alignment = .center
            t.wantsLayer = true; t.drawsBackground = true; t.backgroundColor = NSColor(srgbRed: 1, green: 0.85, blue: 0.2, alpha: 1); t.layer?.cornerRadius = 4; t.layer?.borderWidth = 1; t.layer?.borderColor = NSColor.black.withAlphaComponent(0.5).cgColor
            let w: CGFloat = i < 9 ? 18 : 25
            t.frame = CGRect(x: min(max(f.minX - screen.minX - 3, 0), screen.width - w), y: min(max(screen.height - (f.minY - screen.minY) - 14, 0), screen.height - 17), width: w, height: 17); v.addSubview(t)
        }
        p.contentView = v; p.setFrame(Self.flip(screen), display: true); p.orderFrontRegardless(); labels = p
    }

    func say(_ text: String, good: Bool = true, for seconds: Double = 1.8) {
        if caption == nil { caption = Self.panel(.popUpMenu) }
        let h = NSHostingView(rootView: HStack(spacing: 10) { Image(systemName: good ? "waveform" : "questionmark.circle.fill").foregroundStyle(good ? Color.accentColor : .orange); Text(text).lineLimit(2) }
            .font(.title3.weight(.medium)).foregroundStyle(.white).padding(.horizontal, 20).padding(.vertical, 12).background(Color.black.opacity(0.82), in: Capsule()).fixedSize())
        let s = Display.tracked.frame, z = h.fittingSize
        caption!.contentView = h; caption!.setFrame(Self.flip(CGRect(x: s.midX - z.width / 2, y: s.maxY - z.height - 96, width: z.width, height: z.height)), display: true); caption!.orderFrontRegardless()
        captionTimer?.invalidate(); captionTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.caption?.orderOut(nil) } }
    }

    func dot(_ show: Bool) {
        guard show else { dot?.orderOut(nil); dot = nil; return }
        let p = Self.panel(.popUpMenu), s = Display.tracked.frame, z = CGSize(width: 360, height: 180)
        p.contentView = NSHostingView(rootView: VStack(spacing: 14) {
            ZStack { Circle().fill(.black.opacity(0.85)); Circle().stroke(Color.accentColor, lineWidth: 5).padding(6); Circle().fill(.white).frame(width: 11, height: 11) }.frame(width: 64, height: 64)
            Text("Look at the dot").font(.title3.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 8).background(.black.opacity(0.85), in: Capsule())
        }.frame(width: z.width, height: z.height, alignment: .top).padding(.top, z.height / 2 - 32))
        p.setFrame(Self.flip(CGRect(x: s.midX - z.width / 2, y: s.midY - z.height / 2, width: z.width, height: z.height)), display: true); p.orderFrontRegardless(); dot = p
    }
    func clear() { outline(nil); number([], on: .zero); dot(false) }
}
