#if DEBUG
import GazeCore
import SwiftUI

/// `Saccade --snapshots <folder>` renders every screen to PNG so the design can be reviewed without a camera.
@MainActor enum Snapshots {
    static func write(to dir: URL) {
        let fx = try! FeatureExtractor(); var sim = try! Simulator(seed: 2)
        let s = CalibrationSession(size: Simulator.screen, seed: 3); var t = 0.0
        while !s.isFinished { t += 1.0 / 30; s.tick(t); s.add(fx.extract(sim.observe(s.display(at: t).point, head: .init(), time: t)), isBlink: false, time: t) }
        let result = try! s.train(), profile = Profile(model: result.model, error: 72, screen: Display.tracked.size)
        let big = CGSize(width: Display.tracked.frame.width, height: Display.tracked.frame.height)

        let m = AppModel()
        m.preview(profile: nil, access: .notDetermined, on: false); shot("setup", MainView().environmentObject(m), nil, dir)
        m.preview(profile: profile, access: .authorized, on: true)
        shot("settings", MainView().environmentObject(m), nil, dir); shot("menu", MenuView().environmentObject(m), nil, dir)
        let old = (m.mode, m.handsFree); m.mode = .follow; m.handsFree = .dwell
        shot("menu-follow", MenuView().environmentObject(m), nil, dir); (m.mode, m.handsFree) = old

        let c = CalibrationController(display: .tracked, previousError: nil)
        shot("cal-ready", CalibrationView(c: c), big, dir)
        c.step = .running; c.dot = CGPoint(x: 1100, y: 250); c.ring = 0.6; shot("cal-running", CalibrationView(c: c), big, dir)
        c.step = .done(result); shot("cal-result", CalibrationView(c: c), big, dir)
    }
    static func shot(_ name: String, _ view: some View, _ size: CGSize?, _ dir: URL) {
        let h = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: size ?? h.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = h; w.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let r = h.bitmapImageRepForCachingDisplay(in: h.bounds)!; h.cacheDisplay(in: h.bounds, to: r)
        try! r.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name + ".png")); w.orderOut(nil)
    }
}
#endif
