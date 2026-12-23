import AVFoundation
import Carbon.HIToolbox
import GazeCore
import SwiftUI

struct Profile: Codable {
    var model: PersonalModel, learner = ClickLearner(), error: Float, screen: SIMD2<Float>, created = Date()

    static var url: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Saccade", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("profile.plist")
    }
    static func load() -> Profile? { (try? Data(contentsOf: url)).flatMap { try? PropertyListDecoder().decode(Profile.self, from: $0) } }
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
            } }
        }
        for n in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { if let self, self.resumeOnWake { self.resumeOnWake = false; self.start() } } }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.display = .tracked; self?.objectWillChange.send() } }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshPermissions() } }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.stop(); self?.profile?.save(wait: true) } }
        configureBrain()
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
        camera.start()
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 0.004; RunLoop.main.add(t, forMode: .common); timer = t
    }

    func stop() {
        guard isOn else { return }
        isOn = false; status = .off; timer?.invalidate(); timer = nil; camera.stop(); overlay.hide()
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

    var needsClickPermission: Bool { mode == .follow && handsFree != .off && !canClick }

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
        if status != .tracking { status = .tracking }
        let b = blink.update(r.blink, time: r.time); eyesClosed = b.closed
        // A deliberate blink clicks where the cursor already is. Lowering the lids disturbs the gaze, not the cursor.
        if b.deliberate, mode == .follow, handsFree == .blink, canClick { click(display.local(Pointer.location)) }
        head = SIMD2(r.sample.head[1], r.sample.head[0])
        if b.closed { return }
        let k = display.size / p.screen, predicted = p.model.predict(r.sample)
        raw.append((predicted, r.time)); raw.removeAll { r.time - $0.t > 0.5 }
        let g = filter.add(p.learner.correct(predicted, time: Date().timeIntervalSince1970) * k, time: r.time)
        if showGaze { overlay.gaze(at: display.global(g)) }
    }

    private func click(_ p: SIMD2<Float>) {
        ignoreClicksUntil = ProcessInfo.processInfo.systemUptime + 0.4
        let g = display.global(p); Pointer.click(g); overlay.ripple(at: g)
    }

    func jumpNow() { if isOn { brain.requestJump() } else { start() } }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime, at = Pointer.location, clicks = Pointer.clickCount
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
        let xs = raw.map(\.p.x).sorted(), ys = raw.map(\.p.y).sorted()
        // Only steady looks count: if the eyes were travelling, the click says nothing about them.
        guard xs.last! - xs.first! < 260, ys.last! - ys.first! < 260 else { return }
        let c = display.local(click) / (display.size / p.screen)
        if p.learner.learn(raw: SIMD2(xs[xs.count / 2], ys[ys.count / 2]), clicked: c, time: Date().timeIntervalSince1970, tolerance: max(220, p.error * 2.5)) {
            profile = p
            if p.learner.accepted % 10 == 0 { p.save() }
        }
    }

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

    func forgetMe() { stop(); profile = nil; try? FileManager.default.removeItem(at: Profile.url) }

    #if DEBUG
    private var previewing = false
    func preview(profile p: Profile?, access: AVAuthorizationStatus, on: Bool) { previewing = true; profile = p; cameraAccess = access; isOn = on; status = on ? .tracking : .off }
    #endif
}
