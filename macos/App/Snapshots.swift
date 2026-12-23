#if DEBUG
import GazeCore
import SwiftUI

/// `Saccade --snapshots <folder>` renders every screen to PNG so the design can be reviewed without a camera.
@MainActor enum Snapshots {
    /// Deletes a calibration while saves are queued and tracking is on, then restarts. Run with SACCADE_TEST_FOLDER set.
    static func checkDelete() {
        precondition(ProcessInfo.processInfo.environment["SACCADE_TEST_FOLDER"] != nil)
        let fx = try! FeatureExtractor(); var sim = try! Simulator(seed: 2); let s = CalibrationSession(size: Simulator.screen, seed: 3); var t = 0.0
        while !s.isFinished { t += 1.0 / 30; s.tick(t); s.add(fx.extract(sim.observe(s.display(at: t).point, head: .init(), time: t)), isBlink: false, time: t) }
        let p = Profile(model: try! s.train().model, error: 72, screen: Display.tracked.size); p.save(wait: true)
        try! FileManager.default.copyItem(at: Profile.url, to: Profile.url.deletingLastPathComponent().appendingPathComponent("old.plist"))
        let m = AppModel(); m.preview(profile: p, access: .authorized, on: true); for _ in 0..<20 { p.save() }
        m.forgetMe(); RunLoop.main.run(until: Date().addingTimeInterval(1))
        let gone = !FileManager.default.fileExists(atPath: Profile.url.path) && Profile.load() == nil
        print(gone ? "deleted for good" : "STILL THERE"); exit(gone ? 0 : 1)
    }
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
        #if !APPSTORE
        shot("commands", CommandsView(), nil, dir)
        #endif
        shot("menu-follow", MenuView().environmentObject(m), nil, dir); (m.mode, m.handsFree) = old

        // 145 pt is what a real first calibration measured; the simulated figure would mislead shoppers.
        m.preview(profile: Profile(model: result.model, error: 145, screen: Display.tracked.size), access: .authorized, on: true)
        store(m, dir)

        let c = CalibrationController(display: .tracked, previousError: nil)
        shot("cal-ready", CalibrationView(c: c), big, dir)
        c.step = .running; c.dot = CGPoint(x: 1100, y: 250); c.ring = 0.6; shot("cal-running", CalibrationView(c: c), big, dir)
        c.step = .done(result); shot("cal-result", CalibrationView(c: c), big, dir)
    }
    /// 2880 × 1800 App Store screenshots built from the app's real views.
    static func store(_ m: AppModel, _ dir: URL) {
        let size = CGSize(width: 1440, height: 900)
        func page(_ name: String, _ title: String, _ text: String, _ view: some View) {
            let card = view.environmentObject(m).background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 18)).clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.14))).shadow(color: .black.opacity(0.5), radius: 40, y: 20)
            shot(name, HStack(spacing: 70) {
                VStack(alignment: .leading, spacing: 20) {
                    Text(title).font(.system(size: 62, weight: .bold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                    Text(text).font(.system(size: 25)).foregroundStyle(.white.opacity(0.72)).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                }.frame(width: 560, alignment: .leading)
                card
            }.frame(width: size.width, height: size.height)
                .background(LinearGradient(colors: [Color(red: 0.055, green: 0.23, blue: 0.26), Color(red: 0.02, green: 0.09, blue: 0.11)], startPoint: .top, endPoint: .bottom))
                .environment(\.colorScheme, .dark).environment(\.controlActiveState, .key), size, dir)
        }
        let old = m.mode
        m.mode = .jump; page("store-1", "Look. Nudge. You're there.", "Look at something and nudge the trackpad. The cursor jumps near it, and your finger does the last bit.", MenuView().scaleEffect(1.5).frame(width: 480, height: 375))
        m.mode = .follow; page("store-3", "Or let it follow your eyes", "The cursor rests where you look. A small head movement slides it the last bit.", MenuView().scaleEffect(1.5).frame(width: 480, height: 375))
        m.mode = .jump; page("store-4", "Private by design", "Video is never saved. Saccade has no network access, so nothing can leave your Mac.", MainView())
        m.mode = old
        let c = CalibrationController(display: .tracked, previousError: nil)
        c.step = .running; c.dot = CGPoint(x: 440, y: 120); c.ring = 0.6
        page("store-2", "Learns your eyes in about a minute", "Follow a dot around the screen. Saccade then tells you how accurate it is for you.", CalibrationView(c: c).frame(width: 600, height: 400))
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
