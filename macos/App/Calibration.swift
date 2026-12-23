import AppKit
import GazeCore
import SwiftUI

private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor final class CalibrationController: ObservableObject {
    enum Step { case ready, running, training, done(CalibrationSession.Result), failed(String) }
    @Published var step = Step.ready
    @Published var reading: Camera.Reading?
    @Published var dot = CGPoint.zero
    @Published var ring = 0.0
    @Published var waiting = false
    let display: Display, previousError: Float?
    var onClose: ((CalibrationSession.Result?) -> Void)?
    private(set) var session: CalibrationSession
    private var window: NSWindow?, timer: Timer?, keys: Any?

    init(display: Display, previousError: Float?) {
        self.display = display; self.previousError = previousError
        session = CalibrationSession(size: display.size)
    }

    func show() {
        guard let screen = display.screen else { close(nil); return }
        let w = KeyWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .screenSaver; w.backgroundColor = .black; w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.contentView = NSHostingView(rootView: CalibrationView(c: self))
        w.setFrame(screen.frame, display: true)
        NSApp.activate(); w.makeKeyAndOrderFront(nil); window = w
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let code = e.keyCode
            let handled = MainActor.assumeIsolated { self?.key(code) ?? false }
            return handled ? nil : e
        }
    }

    private func key(_ code: UInt16) -> Bool {
        switch code {
        case 53: cancel(); return true
        case 36, 49, 76: primary(); return true
        default: return false
        }
    }

    /// What the Space / Return key does right now.
    func primary() {
        switch step {
        case .ready: if reading != nil { begin() }
        case .done(let r): close(r)
        case .failed: restart()
        default: break
        }
    }
    func cancel() { close(nil) }
    func restart() { session = CalibrationSession(size: display.size); step = .ready }
    func fail(_ m: String) { stopTimer(); step = .failed(m) }

    func begin() {
        step = .running; NSCursor.setHiddenUntilMouseMoves(true)
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    func receive(_ r: Camera.Reading?) {
        reading = r
        if case .running = step, let r { session.add(r.sample, isBlink: r.blink > 0.5, time: r.time) }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        session.tick(now)
        let d = session.display(at: now)
        dot = CGPoint(x: CGFloat(d.point.x), y: CGFloat(d.point.y)); ring = d.ring; waiting = session.isWaitingForFace
        guard session.isFinished else { return }
        stopTimer(); step = .training
        let s = session
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Swift.Result { try s.train() }
            DispatchQueue.main.async { switch r { case .success(let v): self.step = .done(v); case .failure(let e): self.step = .failed(e.localizedDescription) } }
        }
    }
    private func stopTimer() { timer?.invalidate(); timer = nil }
    private func close(_ r: CalibrationSession.Result?) {
        stopTimer(); if let keys { NSEvent.removeMonitor(keys) }; keys = nil
        window?.orderOut(nil); window = nil
        let f = onClose; onClose = nil; f?(r)
    }
}

struct CalibrationView: View {
    @ObservedObject var c: CalibrationController

    var body: some View {
        ZStack {
            Color(white: 0.07)
            switch c.step {
            case .ready: ready
            case .running: running
            case .training: VStack(spacing: 16) { ProgressView().controlSize(.large); Text("Learning your eyes…").font(.title2) }
            case .done(let r): ResultView(r: r, display: c.display, previous: c.previousError, use: c.primary, again: c.restart, cancel: c.cancel)
            case .failed(let m):
                VStack(spacing: 18) {
                    Text("That didn't work").font(.largeTitle.bold()); Text(m).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 520)
                    HStack { Button("Cancel", action: c.cancel); Button("Try again", action: c.restart).buttonStyle(.borderedProminent) }.controlSize(.large)
                }
            }
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark).ignoresSafeArea()
    }

    private var hint: (text: String, good: Bool) {
        guard let r = c.reading else { return ("Looking for your face…", false) }
        if r.distance > 1.3 { return ("Move a little closer", false) }
        if abs(r.faceCentre.x - 0.5) > 0.22 { return ("Sit in the middle of the picture", false) }
        return ("Perfect, I can see your eyes", true)
    }

    private var ready: some View {
        VStack(spacing: 26) {
            Text("Follow the dot with your eyes").font(.system(size: 40, weight: .bold))
            Text("It takes about a minute. Sit the way you normally do, with light on your face.").font(.title3).foregroundStyle(.secondary)
            Label(hint.text, systemImage: hint.good ? "checkmark.circle.fill" : "eye.slash")
                .font(.title3.weight(.medium)).foregroundStyle(hint.good ? Color.accentColor : .orange)
                .padding(.horizontal, 20).padding(.vertical, 12).background(.white.opacity(0.07), in: Capsule())
            HStack(spacing: 12) {
                Button("Cancel", action: c.cancel)
                Button("Start", action: c.primary).buttonStyle(.borderedProminent).disabled(c.reading == nil)
            }.controlSize(.extraLarge)
            Text("Space to start, Esc to stop at any time").font(.callout).foregroundStyle(.tertiary)
        }
    }

    private var caption: String {
        if c.waiting { return "I can't see your eyes. Come back into view and we'll carry on" }
        switch c.session.phase {
        case .still: return "Look at the dot"
        case .moving: return "Keep looking at the dot while slowly moving your head"
        case .check: return "Last few. Sit normally again"
        }
    }

    private var running: some View {
        GeometryReader { g in
            // The words stay away from the dot so they don't pull the eyes to them.
            Text(caption).font(.title2.weight(.medium)).foregroundStyle(c.waiting ? .orange : .white.opacity(0.65))
                .position(x: g.size.width / 2, y: c.dot.y < g.size.height / 2 ? g.size.height * 0.72 : g.size.height * 0.28)
                .animation(.easeInOut(duration: 0.25), value: c.dot.y < g.size.height / 2)
            Capsule().fill(.white.opacity(0.1)).frame(width: 200, height: 4)
                .overlay(alignment: .leading) { Capsule().fill(Color.accentColor).frame(width: 200 * c.session.progress) }
                .position(x: g.size.width / 2, y: g.size.height - 24)
            ZStack {
                Circle().stroke(.white.opacity(0.18), lineWidth: 4)
                Circle().trim(from: 0, to: c.ring).stroke(Color.accentColor, style: .init(lineWidth: 4, lineCap: .round)).rotationEffect(.degrees(-90))
                Circle().fill(.white).frame(width: 9, height: 9)
            }
            .frame(width: 44, height: 44).scaleEffect(1.15 - 0.35 * c.ring).position(c.dot)
        }
    }
}

struct ResultView: View {
    let r: CalibrationSession.Result, display: Display, previous: Float?
    let use: () -> Void, again: () -> Void, cancel: () -> Void

    private var verdict: (String, String) {
        switch r.error {
        case ..<90: ("Excellent", "Accurate enough to land on most buttons.")
        case ..<150: ("Good", "The cursor lands close by, and a small nudge finishes the job.")
        case ..<230: ("Usable", "Good for crossing the screen. More light or sitting closer usually improves this.")
        default: ("Not great", "Try again with light in front of you, sitting a bit closer, glasses clean.")
        }
    }

    var body: some View {
        GeometryReader { g in
            ForEach(Array(r.checks.enumerated()), id: \.offset) { _, k in
                let a = CGPoint(x: CGFloat(k.target.x), y: CGFloat(k.target.y)), b = CGPoint(x: CGFloat(k.predicted.x), y: CGFloat(k.predicted.y))
                Path { $0.move(to: a); $0.addLine(to: b) }.stroke(Color.accentColor.opacity(0.5), lineWidth: 2)
                Circle().stroke(.white.opacity(0.5), lineWidth: 2).frame(width: 22, height: 22).position(a)
                Circle().fill(Color.accentColor).frame(width: 12, height: 12).position(b)
            }
            VStack(spacing: 14) {
                Text(verdict.0).font(.system(size: 44, weight: .bold))
                Text("Typically \(String(format: "%.1f", r.error / display.pointsPerCM)) cm from where you look").font(.title2).foregroundStyle(Color.accentColor)
                Text(verdict.1).foregroundStyle(.secondary)
                if let p = previous { Text(r.error < p ? "Better than your last calibration (\(cm(p)))." : "Your last calibration was better (\(cm(p))).").font(.callout).foregroundStyle(.secondary) }
                Divider().frame(width: 380)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Models tried on your eyes").font(.callout.weight(.semibold))
                    ForEach(r.model.contest, id: \.family) { e in
                        HStack { Image(systemName: e.family == r.model.spec.family.rawValue ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accentColor)
                            Text(e.family); Spacer(); Text(cm(e.medianError)).monospacedDigit().foregroundStyle(.secondary) }
                    }
                }.font(.callout).frame(width: 380)
                HStack(spacing: 12) {
                    if previous != nil { Button("Keep the old one", action: cancel) }
                    Button("Try again", action: again)
                    Button("Use this", action: use).buttonStyle(.borderedProminent)
                }.controlSize(.extraLarge).padding(.top, 8)
                Text("White rings are where the dot was, filled dots are where I thought you looked.").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(36).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 24)).position(x: g.size.width / 2, y: g.size.height / 2)
        }
    }
    private func cm(_ e: Float) -> String { String(format: "%.1f cm", e / display.pointsPerCM) }
}
