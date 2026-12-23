#if !APPSTORE
import AppKit
import AVFoundation
import SwiftUI
import VoiceCore

/// Listens for spoken commands and carries them out.
@MainActor final class VoiceController: ObservableObject {
    enum State: Equatable { case off, starting, listening, asleep, dictating, failed(String) }
    @Published private(set) var state = State.off
    @Published private(set) var heard = ""
    @AppStorage("useOpenWhispr") var useOpenWhispr = true

    unowned let model: AppModel
    var signs: Signs { model.signs }
    private var listener: AnyObject?, tracker = PhraseTracker(), timer: Timer?, items: [UI.Item] = [], itemsShown = Date.distantPast
    private var scrolling: Int32 = 0, dictationStart: TimeInterval = 0, dictatingWithWhispr = false, deafUntil: TimeInterval = 0, session = 0

    init(model: AppModel) { self.model = model }

    static let whisprID = "com.gizmolabs.openwhispr"
    static var whisprInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: whisprID) != nil }
    private var whisprRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.whisprID).isEmpty }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var isOn: Bool { state != .off && !isFailed }
    private var isFailed: Bool { if case .failed = state { true } else { false } }

    // MARK: Listening

    func start() {
        guard !isOn else { return }
        guard #available(macOS 26, *) else { state = .failed(VoiceError.unsupported.localizedDescription); return }
        state = .starting; session += 1; let mine = session
        Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { state = .failed("Allow the microphone in System Settings › Privacy & Security › Microphone."); return }
            let l = VoiceListener()
            l.onPhrase = { [weak self] s, f in DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.session == mine { self.hear(s, f) } } } }
            l.onFailure = { [weak self] e in DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.session == mine { self.stop(); self.state = .failed(e.localizedDescription) } } } }
            do { try await l.prepare(); guard session == mine, state == .starting else { l.stop(); return }; try l.startMicrophone() } catch { l.stop(); if session == mine { state = .failed(error.localizedDescription) }; return }
            listener = l; state = .listening; tracker = PhraseTracker()
            let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(t, forMode: .common); timer = t
            signs.say("Listening. Say “help” to see what you can say", for: 3)
        }
    }

    func stop() {
        session += 1; timer?.invalidate(); timer = nil; scrolling = 0; hideNumbers()
        if #available(macOS 26, *) { (listener as? VoiceListener)?.stop() }
        listener = nil; state = .off
    }

    private func hear(_ s: String, _ final: Bool) {
        if state == .dictating {
            _ = tracker.update(s, isFinal: final, now: now)
            if final, !dictatingWithWhispr { let t = s.trimmingCharacters(in: .whitespaces); if !t.isEmpty { Keys.type(t + " ") } }
            return
        }
        guard now > deafUntil else { tracker.reset(); return }
        run(tracker.update(s, isFinal: final, now: now))
    }

    private func tick() {
        if scrolling != 0 { Keys.scroll(scrolling) }
        if !items.isEmpty, Date().timeIntervalSince(itemsShown) > 15 { hideNumbers() }
        if state == .dictating {
            // Stopping by silence keeps command words out of the dictated text.
            let spoke = tracker.lastSpeech > dictationStart
            if spoke ? now - tracker.lastSpeech > 2.2 : now - dictationStart > 8 { endDictation() }
        } else if now > deafUntil { run(tracker.tick(now)) }
    }

    private func run(_ hits: [PhraseTracker.Hit]) {
        for h in hits {
            heard = h.phrase
            if state == .asleep { if h.command == .wake { state = .listening; signs.say("Listening again") }; continue }
            // Only obey someone who is actually in front of the Mac.
            guard model.someoneIsThere || h.command == .wake else { continue }
            Log.voice.info("command \(String(describing: h.command).prefix(24), privacy: .private)")
            perform(h.command)
        }
    }

    // MARK: Doing

    private func perform(_ c: VoiceCommand) {
        if c != .stop { scrolling = 0 }
        switch c { // these work without the macOS approval
        case .sleep: state = .asleep; hideNumbers(); signs.say("Sleeping. Say “wake up” to continue"); return
        case .wake: signs.say("I'm listening"); return
        case .stop: signs.say("Stopped", for: 0.8); return
        case .help: NotificationCenter.default.post(name: Delegate.showCommands, object: nil); return
        case .recenter: model.recenter(); return
        case .track(let on): on ? model.start() : model.stop(); signs.say(on ? "Following your eyes" : "Eye tracking off"); return
        case .hideNumbers: hideNumbers(); return
        case .openApp(let n): if openApp(n) { return }
        default: break
        }
        guard UI.allowed else { signs.say("macOS hasn't allowed Saccade to control apps yet. See the menu", good: false, for: 4); model.askForControl(); return }

        let p = model.aim, area = usableArea()
        switch c {
        case .window(let a):
            UI.queue.async {
                let w = UI.window(at: p), ok = w.map { UI.perform(a, on: $0, area: area) } ?? (a == .restore && UI.unminimize())
                DispatchQueue.main.async { self.signs.say(ok ? Self.done[a]! : "This window won't let me do that", good: ok) }
            }
        case .click(let k): hideNumbers(); model.click(k, near: p)
        case .clickNamed(let n), .openApp(let n):
            signs.say("Looking for “\(n)”", for: 2.5)
            UI.queue.async {
                let i = UI.find(n, near: p)
                DispatchQueue.main.async {
                    guard let i else { self.signs.say("I can't find “\(n)”. Try “show numbers”", good: false, for: 3); return }
                    self.hideNumbers(); self.model.click(.left, exactly: i.frame, teaches: true); self.signs.say("Clicked \(i.label.prefix(30))")
                }
            }
        case .showNumbers:
            signs.say("Finding everything you can click…", for: 2)
            UI.queue.async {
                let found = UI.numbered(near: p)
                DispatchQueue.main.async {
                    self.items = found; self.itemsShown = Date(); self.tracker.numbersShown = !found.isEmpty; self.signs.number(found.map(\.frame), on: Display.tracked.frame)
                    self.signs.say(found.isEmpty ? "I can't see anything to click here" : "Say a number", good: !found.isEmpty)
                }
            }
        case .number(let n):
            guard items.indices.contains(n - 1) else { signs.say("There's no \(n)", good: false); return }
            let f = items[n - 1].frame; hideNumbers(); model.click(.left, exactly: f, teaches: true)
        case .scroll(let s):
            switch s {
            case .down: glideScroll(-1); case .up: glideScroll(1)
            case .keepDown: scrolling = -14; signs.say("Scrolling. Say “stop”"); case .keepUp: scrolling = 14; signs.say("Scrolling. Say “stop”")
            case .top: Keys.toEdge(top: true); case .bottom: Keys.toEdge(top: false)
            }
        case .key(let k): Keys.press(k); signs.say(heard, for: 0.9)
        case .type(let t): Keys.type(t)
        case .dictate: beginDictation()
        default: break
        }
    }

    private static let done: [VoiceCommand.Window: String] = [.close: "Closed", .minimize: "Minimized", .enlarge: "Enlarged", .restore: "Restored", .fullScreen: "Full screen", .leftHalf: "Left half", .rightHalf: "Right half"]

    private func usableArea() -> CGRect {
        let d = Display.tracked; guard let s = d.screen, let h = NSScreen.screens.first?.frame.height else { return d.frame }
        return CGRect(x: s.visibleFrame.minX, y: h - s.visibleFrame.maxY, width: s.visibleFrame.width, height: s.visibleFrame.height)
    }

    private func glideScroll(_ dir: Int32) { for i in 0..<14 { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.016) { Keys.scroll(dir * Int32(62 - i * 4)) } } }
    private func hideNumbers() { items = []; tracker.numbersShown = false; signs.number([], on: .zero) }

    private func openApp(_ name: String) -> Bool {
        let fm = FileManager.default; var best: (URL, Double)?
        for d in ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications"] {
            for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where f.hasSuffix(".app") { let s = NameMatcher.score(spoken: name, label: String(f.dropLast(4))); if s > best?.1 ?? 0.7 { best = (URL(fileURLWithPath: d).appendingPathComponent(f), s) } }
        }
        if best == nil, NameMatcher.score(spoken: name, label: "Finder") == 1 { best = (URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), 1) }
        if best == nil, NameMatcher.score(spoken: name, label: "chrome") == 1 { best = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome").map { ($0, 1) } }
        guard let u = best?.0 else { return false }
        NSWorkspace.shared.openApplication(at: u, configuration: .init()); signs.say("Opening \(u.deletingPathExtension().lastPathComponent)"); return true
    }

    // MARK: Dictation

    private func beginDictation() {
        dictatingWithWhispr = useOpenWhispr && whisprRunning
        tracker.reset(); state = .dictating; dictationStart = now + 0.3
        if dictatingWithWhispr { Keys.globe() }
        signs.say(dictatingWithWhispr ? "OpenWhispr is listening. Pause when you're done" : "Speak now. Pause when you're done", for: 4)
    }
    private func endDictation() {
        if dictatingWithWhispr { Keys.globe() }
        tracker.reset(); state = .listening; deafUntil = now + 1; signs.say("Done dictating", for: 1.2)
    }
}

struct CommandsView: View {
    private let groups: [(String, [(String, String)])] = [
        ("Windows", [("Close", "Close the window you're looking at"), ("Minimize", "Send it to the Dock"), ("Enlarge", "Fill the screen"), ("Restore", "Back to the size before"), ("Full screen", "Enter or leave full screen"), ("Left half / Right half", "Snap to one side")]),
        ("Clicking", [("Click", "What's outlined near your eyes"), ("Click Save", "Anything you can see, by name"), ("Show numbers", "Label everything, then say a number"), ("Double click / Right click", "")]),
        ("Moving around", [("Scroll down / up", ""), ("Keep scrolling", "Until you say “stop”"), ("Go back / Next tab / New tab", ""), ("Open Safari", "Any app")]),
        ("Writing", [("Type hello there", "Types what follows"), ("Dictate", "Speak freely, then pause for two seconds"), ("Enter / Delete / Undo / Copy / Paste", "")]),
        ("Saccade", [("Recenter", "Fix the cursor if it's landing off to one side"), ("Stop tracking / Start tracking", ""), ("Go to sleep / Wake up", "Pause and resume listening")]),
    ]
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 18) {
            Text("What you can say").font(.largeTitle.bold())
            Text("Say just the command, then pause. Ordinary conversation is ignored.").foregroundStyle(.secondary)
            ForEach(groups, id: \.0) { g in VStack(alignment: .leading, spacing: 7) {
                Text(g.0).font(.headline).foregroundStyle(Color.accentColor)
                ForEach(g.1, id: \.0) { c in HStack(alignment: .firstTextBaseline) { Text("“\(c.0)”").fontWeight(.medium).frame(width: 260, alignment: .leading); Text(c.1).foregroundStyle(.secondary) } }
            } }
        }.padding(28).frame(maxWidth: .infinity, alignment: .leading) }.frame(width: 600, height: 640)
    }
}
#endif
