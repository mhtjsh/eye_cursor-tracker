import AVFoundation
import Carbon.HIToolbox
import GazeCore
import SwiftUI
#if !APPSTORE
import ServiceManagement
import VoiceCore
#endif

struct Profile: Codable {
    var model: PersonalModel, learner = ClickLearner(), error: Float, screen: SIMD2<Float>, created = Date()

    private static var folder: URL {
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["SACCADE_TEST_FOLDER"] { return URL(fileURLWithPath: p) } // never touch real data in checks
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Saccade", isDirectory: true)
    }
    /// Earlier DMG versions were sandboxed and kept the file in their container.
    private static var oldURL: URL {
        #if DEBUG
        if ProcessInfo.processInfo.environment["SACCADE_TEST_FOLDER"] != nil { return folder.appendingPathComponent("old.plist") }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Containers/io.github.mhtjsh.saccade/Data/Library/Application Support/Saccade/profile.plist")
    }
    static var url: URL {
        let d = folder
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("profile.plist")
    }
    static func load() -> Profile? {
        if !FileManager.default.fileExists(atPath: url.path), oldURL != url { try? FileManager.default.moveItem(at: oldURL, to: url) }
        return (try? Data(contentsOf: url)).flatMap { try? PropertyListDecoder().decode(Profile.self, from: $0) }
    }
    /// Waits for any save already on its way, so nothing can bring the file back.
    static func delete() { disk.sync { for u in [url, oldURL] { try? FileManager.default.removeItem(at: u) } } }

    private static let disk = DispatchQueue(label: "saccade.profile", qos: .utility)
    /// `wait` is for quitting: the process must not exit before the file is written.
    func save(wait: Bool = false) {
        let write = {
            let e = PropertyListEncoder(); e.outputFormat = .binary
            try? e.encode(self).write(to: Self.url, options: .atomic)
        }
        if wait { Self.disk.sync(execute: write) } else { Self.disk.async(execute: write) }
    }
}

@MainActor final class AppModel: ObservableObject {
    enum HandsFree: String, CaseIterable { case off, dwell, blink }
    enum Status: Equatable { case off, starting, tracking, noFace, problem(String) }

    @Published private(set) var status = Status.off
    @Published private(set) var isOn = false
    @Published private(set) var profile = Profile.load()
    @Published private(set) var cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var canClick = Pointer.canClick
    @Published private(set) var calibration: CalibrationController?
    @AppStorage("mode") private var modeRaw = PointerBrain.Mode.jump.rawValue
    @AppStorage("handsFree") private var handsFreeRaw = HandsFree.off.rawValue
    @AppStorage("jumpOnNudge") var jumpOnNudge = true { didSet { configureBrain() } }
    @AppStorage("headTuning") var headTuning = true { didSet { configureBrain() } }
    @AppStorage("showGaze") var showGaze = false { didSet { if !showGaze { overlay.hide() } } }
    @AppStorage("learnFromClicks") var learnFromClicks = true { didSet { objectWillChange.send() } }

    var mode: PointerBrain.Mode { get { .init(rawValue: modeRaw) ?? .jump } set { modeRaw = newValue.rawValue; configureBrain() } }
    var handsFree: HandsFree { get { Pointer.offersClicking ? .init(rawValue: handsFreeRaw) ?? .off : .off } set { handsFreeRaw = newValue.rawValue; configureBrain() } }

    #if !APPSTORE
    private(set) lazy var voice = VoiceController(model: self)
    @AppStorage("voiceOn") private var voiceOn = false
    private var aimed: (at: CGPoint, frame: CGRect?)?, stillSince: TimeInterval = 0, lastCursor = CGPoint.zero, asking = false
    #endif
    private var recentring: TimeInterval?
    let signs = Signs()
    let camera = Camera()
    private let overlay = Overlay(), hotKeys = HotKeys()
    private var brain = PointerBrain(), filter = FixationFilter(), display = Display.tracked
    private var timer: Timer?, activity: NSObjectProtocol?, resumeOnWake = false
    private var raw: [(p: SIMD2<Float>, t: TimeInterval)] = [], lastFace: TimeInterval = 0, clickCount: UInt32 = 0, ignoreClicksUntil: TimeInterval = 0
    private var blink = BlinkDetector(), eyesClosed = false, head = SIMD2<Float>.zero, permissionPoll: Timer?

    init() {
        camera.onReading = { [weak self] r in MainActor.assumeIsolated { self?.receive(r) } }
        camera.onFailure = { [weak self] e in MainActor.assumeIsolated { self?.fail(e.localizedDescription) } }
        hotKeys.register(1, key: kVK_Space) { [weak self] in MainActor.assumeIsolated { self?.jumpNow() } }
        hotKeys.register(2, key: kVK_ANSI_G) { [weak self] in MainActor.assumeIsolated { self?.toggle() } }
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated {
                guard let self else { return }
                self.calibration?.cancel()
                if self.isOn { self.stop(); self.resumeOnWake = true }
                #if !APPSTORE
                self.voice.stop()
                #endif
            } }
        }
        for n in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { guard let self else { return }
                #if !APPSTORE
                if self.voiceOn { self.voice.start() }
                #endif
                if self.resumeOnWake { self.resumeOnWake = false; self.start() } } }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.display = .tracked; self?.objectWillChange.send() } }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshPermissions() } }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.stop(); self?.profile?.save(wait: true) } }
        configureBrain()
        #if !APPSTORE
        DispatchQueue.main.async { if self.voiceOn, !CommandLine.arguments.contains("--snapshots") { self.voice.start(); self.start() } }
        #endif
    }

    var screenChanged: Bool { profile.map { simd_distance($0.screen, display.size) > 2 } ?? false }
    var accuracyCM: Double? { profile.map { Double($0.error / display.pointsPerCM) } }

    // MARK: Permissions

    func refreshPermissions() {
        #if DEBUG
        if previewing { return }
        #endif
        cameraAccess = AVCaptureDevice.authorizationStatus(for: .video); canClick = Pointer.canClick; configureBrain()
    }
    func askForCamera() {
        if cameraAccess == .notDetermined { AVCaptureDevice.requestAccess(for: .video) { _ in DispatchQueue.main.async { self.refreshPermissions() } } }
        else { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!) }
    }

    // MARK: On / off

    func toggle() { isOn ? stop() : start() }

    func start() {
        guard !isOn, calibration == nil, profile != nil, cameraAccess == .authorized else { return }
        display = .tracked; filter.reset(); raw = []; blink = BlinkDetector(); eyesClosed = false; configureBrain(); brain.reset()
        isOn = true; status = .starting; lastFace = ProcessInfo.processInfo.systemUptime; clickCount = Pointer.clickCount
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Eye tracking")
        camera.start(); recentring = nil
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 0.004; RunLoop.main.add(t, forMode: .common); timer = t
    }

    func stop() {
        guard isOn else { return }
        isOn = false; status = .off; timer?.invalidate(); timer = nil; camera.stop(); overlay.hide(); recentring = nil
        signs.clear()
        #if !APPSTORE
        aimed = nil
        #endif
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        profile?.save()
    }

    private func fail(_ m: String) { calibration?.fail(m); if isOn { stop(); status = .problem(m) } }

    private func configureBrain() {
        brain.settings.mode = mode; brain.settings.jumpOnNudge = jumpOnNudge; brain.settings.headTuning = headTuning
        brain.settings.expectedError = profile?.error ?? 120
        brain.settings.dwellSeconds = mode == .follow && handsFree == .dwell && canClick ? 0.8 : nil
        filter.jump = max(110, brain.settings.expectedError * 1.1)
        watchPermission()
        objectWillChange.send()
    }

    var needsClickPermission: Bool {
        #if APPSTORE
        return false
        #else
        return ((mode == .follow && handsFree != .off) || voiceOn) && !canClick
        #endif
    }

    /// While the person is off in System Settings, notice the approval as soon as it happens.
    private func watchPermission() {
        guard needsClickPermission else { permissionPoll?.invalidate(); permissionPoll = nil; return }
        guard permissionPoll == nil else { return }
        permissionPoll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, Pointer.canClick { self.refreshPermissions() } }
        }
    }

    // MARK: Gaze in, cursor out

    private func receive(_ r: Camera.Reading?) {
        if let c = calibration { c.receive(r); return }
        guard isOn, let p = profile else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let r else { if now - lastFace > 1, status != .noFace { status = .noFace; filter.reset(); overlay.hide() }; return }
        lastFace = now
        if status != .tracking { let first = status == .starting; status = .tracking; if first { recenter() } }
        let b = blink.update(r.blink, time: r.time); eyesClosed = b.closed
        // A deliberate blink clicks where the cursor already is. Lowering the lids disturbs the gaze, not the cursor.
        if b.deliberate { Log.gaze.info("slow blink, can click: \(self.canClick)") }
        if b.deliberate, mode == .follow, handsFree == .blink, canClick { click(display.local(Pointer.location)) }
        head = SIMD2(r.sample.head[1], r.sample.head[0])
        if b.closed { return }
        let k = display.size / p.screen, predicted = p.model.predict(r.sample)
        raw.append((predicted, r.time)); raw.removeAll { r.time - $0.t > 0.5 }
        if finishRecentring(at: r.time) { return }
        let g = filter.add(p.learner.correct(predicted, time: Date().timeIntervalSince1970) * k, time: r.time)
        if showGaze { overlay.gaze(at: display.global(g)) }
    }

    private func click(_ p: SIMD2<Float>) {
        #if APPSTORE
        ignoreClicksUntil = ProcessInfo.processInfo.systemUptime + 0.4
        let g = display.global(p); Pointer.click(g); overlay.ripple(at: g)
        #else
        click(.left, near: display.global(p))
        #endif
    }

    func jumpNow() { if isOn { brain.requestJump() } else { start() } }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime, at = Pointer.location, clicks = Pointer.clickCount
        if recentring != nil { return }
        #if !APPSTORE
        lookForTarget(at, now)
        #endif
        if clicks != clickCount { clickCount = clicks; if now > ignoreClicksUntil { learn(from: at, now: now) } }
        let action = brain.tick(.init(now: now, cursor: display.local(at), moveCount: Pointer.moveCount, buttonDown: Pointer.buttonDown, gaze: filter.point,
                                      gazeTime: lastFace, gazeStable: filter.isStable, head: head, eyesClosed: eyesClosed))
        switch action {
        case .none: overlay.endDwell()
        case .jump(let p): let g = display.global(p); Pointer.warp(g); overlay.ripple(at: g)
        case .move(let p): Pointer.warp(display.global(p)); overlay.endDwell()
        case .dwell(let p, let f): overlay.dwell(at: display.global(p), progress: f)
        case .click(let p): click(p)
        }
    }

    private func learn(from click: CGPoint, now: TimeInterval) {
        guard learnFromClicks, var p = profile, display.frame.contains(click), raw.count >= 4 else { return }
        guard let m = steadyRaw(limit: 130) else { Log.gaze.info("click not learned: eyes were moving"); return }
        let c = display.local(click) / (display.size / p.screen)
        let ok = p.learner.learn(raw: m, clicked: c, time: Date().timeIntervalSince1970, tolerance: max(330, p.error * 3))
        Log.gaze.info("click \(ok ? "learned" : "rejected", privacy: .public), \(Int(simd_distance(p.learner.correct(m, time: Date().timeIntervalSince1970), c))) pt from estimate")
        if ok {
            profile = p
            if p.learner.accepted % 10 == 0 { p.save() }
        }
    }

    /// The middle of the recent estimates, or nil if they were spread out (typical deviation above `limit`).
    /// Judged by the median, because a single wild frame says nothing about where the eyes were.
    private func steadyRaw(limit: Float) -> SIMD2<Float>? {
        guard raw.count >= 4 else { return nil }
        let xs = raw.map(\.p.x).sorted(), ys = raw.map(\.p.y).sorted(), m = SIMD2(xs[xs.count / 2], ys[ys.count / 2])
        return raw.map { simd_distance($0.p, m) }.sorted()[raw.count / 2] < limit ? m : nil
    }

    /// One look at a dot in the middle of the screen corrects for sitting differently than during calibration.
    func recenter() {
        guard isOn, status == .tracking, recentring == nil else { return }
        recentring = ProcessInfo.processInfo.systemUptime + 1.7; raw = []; signs.outline(nil); signs.dot(true)
    }
    private func finishRecentring(at t: TimeInterval) -> Bool {
        guard let end = recentring else { return false }
        guard t >= end else { return true }
        recentring = nil; filter.reset(); brain.reset()
        signs.dot(false)
        guard var p = profile else { return true }
        let middle = p.screen / 2, m = steadyRaw(limit: 150), off = m.map { simd_distance($0, middle) } ?? 0
        Log.gaze.info("recentre: steady \(m != nil), off by \(Int(off)) pt")
        if let m, off < 700 { p.learner.recenter(raw: m, target: middle); profile = p; signs.say(off > 60 ? "Adjusted by \(String(format: "%.1f", off / display.pointsPerCM)) cm" : "Eyes are centered") }
        else { signs.say(m == nil ? "I couldn't see a steady look. Try again from the menu" : "That's far off. Please recalibrate", good: false, for: 3.5) }
        return true
    }

    #if !APPSTORE
    // MARK: Hands-free

    var voiceEnabled: Bool { get { voiceOn } set { voiceOn = newValue; newValue ? voice.start() : voice.stop(); configureBrain(); if newValue && !canClick { askForControl() } } }
    var opensAtLogin: Bool { get { SMAppService.mainApp.status == .enabled } set { try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister(); objectWillChange.send() } }
    private var asked: Bool { get { asking } set { asking = newValue } }
    func askForControl() { if !asked { asked = true; Pointer.requestClicking() } }

    /// While tracking, someone must have been in view in the last few seconds.
    var someoneIsThere: Bool { !isOn || ProcessInfo.processInfo.systemUptime - lastFace < 3 }
    /// The spot spoken commands refer to.
    var aim: CGPoint { mode == .jump && isOn && status == .tracking ? filter.point.map(display.global) ?? Pointer.location : Pointer.location }
    private var reach: CGFloat { CGFloat(min(max((profile?.error ?? 80) * 0.6, 45), 95)) }

    /// Once the cursor rests, find and outline the control a click would hit.
    private func lookForTarget(_ at: CGPoint, _ now: TimeInterval) {
        if hypot(at.x - lastCursor.x, at.y - lastCursor.y) > 1 { lastCursor = at; stillSince = now }
        if let a = aimed, hypot(at.x - a.at.x, at.y - a.at.y) > 10 { aimed = nil; signs.outline(nil) }
        guard mode == .follow, canClick, aimed == nil, now - stillSince > 0.18 else { return }
        aimed = (at, nil); let r = reach
        UI.queue.async { let i = UI.nearest(to: at, reach: r); DispatchQueue.main.async { if let a = self.aimed, a.at == at, self.isOn { self.aimed = (at, i?.frame); self.signs.outline(i?.frame) } } }
    }

    func click(_ k: VoiceCommand.Click, near p: CGPoint) {
        if let a = aimed, let f = a.frame, hypot(a.at.x - p.x, a.at.y - p.y) < 12 { click(k, exactly: f, from: p); return }
        let r = reach
        UI.queue.async { let i = UI.nearest(to: p, reach: r); DispatchQueue.main.async { self.click(k, exactly: i?.frame ?? CGRect(origin: p, size: .zero), from: p) } }
    }

    /// `teaches`: the target was named out loud, so the eyes were on it and the click is a trustworthy lesson.
    func click(_ k: VoiceCommand.Click, exactly f: CGRect, from p: CGPoint? = nil, teaches: Bool = false) {
        // Stay on the part of a wide control the person was pointing at.
        let inset = f.insetBy(dx: min(f.width * 0.25, 14), dy: min(f.height * 0.25, 8))
        let g = p.map { CGPoint(x: min(max($0.x, inset.minX), inset.maxX), y: min(max($0.y, inset.minY), inset.maxY)) } ?? CGPoint(x: f.midX, y: f.midY)
        ignoreClicksUntil = ProcessInfo.processInfo.systemUptime + 0.6
        if teaches, isOn { learn(from: g, now: ProcessInfo.processInfo.systemUptime) }
        Pointer.click(g, right: k == .right, count: k == .double ? 2 : 1)
        brain.hold(gaze: filter.point); aimed = nil; signs.outline(nil); overlay.ripple(at: g)
    }
    #endif

    // MARK: Calibration

    func calibrate() {
        guard calibration == nil, cameraAccess == .authorized else { return }
        stop(); display = .tracked
        let c = CalibrationController(display: display, previousError: profile?.error)
        c.onClose = { [weak self] r in
            guard let self else { return }
            self.camera.stop(); self.calibration = nil
            if let r {
                let p = Profile(model: r.model, error: r.error, screen: self.display.size)
                self.profile = p; p.save()
                // Give the capture queue a moment to hand the camera over.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.start() }
            }
        }
        calibration = c
        camera.start(); c.show()
    }

    /// The profile goes first: stopping saves whatever profile there is.
    func forgetMe() { calibration?.cancel(); profile = nil; stop(); Profile.delete() }

    #if DEBUG
    private var previewing = false
    func preview(profile p: Profile?, access: AVAuthorizationStatus, on: Bool) { previewing = true; profile = p; cameraAccess = access; isOn = on; status = on ? .tracking : .off }
    #endif
}
