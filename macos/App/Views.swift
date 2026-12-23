import GazeCore
import SwiftUI

/// The menu-bar panel: everything used day to day.
struct MenuView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.openWindow) private var openWindow

    private func showWindow() { openWindow(id: "main"); NSApp.activate() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) { Text("Saccade").font(.headline); Text(m.statusText).font(.callout).foregroundStyle(m.statusIsProblem ? .orange : .secondary) }
                Spacer()
                Toggle("Eye tracking", isOn: .init(get: { m.isOn }, set: { _ in m.toggle() })).toggleStyle(.switch).labelsHidden().disabled(m.profile == nil || m.cameraAccess != .authorized)
            }
            if m.profile == nil || m.cameraAccess != .authorized {
                Button { showWindow() } label: { Text("Finish setting up").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                ModePicker()
                if m.screenChanged { Label("Your screen size changed. Recalibrate for best results.", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
                VStack(alignment: .leading, spacing: 6) { Shortcut(keys: "⌃⌥Space", text: "Bring the cursor to my eyes"); Shortcut(keys: "⌃⌥G", text: "Turn tracking on or off") }
            }
            Divider()
            HStack {
                Button("Recalibrate") { m.calibrate() }.disabled(m.cameraAccess != .authorized)
                Button("Settings") { showWindow() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(16).frame(width: 320)
    }
}

struct Shortcut: View {
    let keys: String, text: String
    var body: some View {
        HStack { Text(text); Spacer(); Text(keys).font(.callout.monospaced()).padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: RoundedRectangle(cornerRadius: 5)) }.font(.callout)
    }
}

struct ModePicker: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Mode", selection: .init(get: { m.mode }, set: { m.mode = $0 })) { Text("Jump").tag(PointerBrain.Mode.jump); Text("Follow").tag(PointerBrain.Mode.follow) }
                .pickerStyle(.segmented).labelsHidden()
            Text(m.mode == .jump ? "Look somewhere, nudge the trackpad, and the cursor is already there." : "The cursor follows your eyes. Use the trackpad any time to take over.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MainView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Group { if m.profile == nil || m.cameraAccess != .authorized { SetupView() } else { SettingsView() } }
            .frame(width: 520, height: 640).onAppear { m.refreshPermissions() }
    }
}

struct SetupView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112)
            Text("Look. Nudge. You're there.").font(.system(size: 30, weight: .bold)).padding(.top, 14)
            Text("Your cursor jumps to whatever you're looking at the moment you nudge the trackpad.").font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(width: 400).padding(.top, 6)
            VStack(spacing: 12) {
                step(1, "Allow the camera", "Video stays on this Mac and is never recorded.", done: m.cameraAccess == .authorized, active: m.cameraAccess != .authorized,
                     button: m.cameraAccess == .denied ? "Open Settings" : "Allow", action: m.askForCamera)
                step(2, "Teach it your eyes", "Follow a dot around the screen for about a minute.", done: m.profile != nil, active: m.cameraAccess == .authorized, button: "Start", action: m.calibrate)
            }.padding(.top, 32)
            Spacer()
        }.padding(32)
    }

    private func step(_ n: Int, _ title: String, _ text: String, done: Bool, active: Bool, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle").font(.title).foregroundStyle(done || active ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.headline); Text(text).font(.callout).foregroundStyle(.secondary) }
            Spacer()
            if active && !done { Button(button, action: action).buttonStyle(.borderedProminent).controlSize(.large) }
        }
        .padding(16).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14)).opacity(done || active ? 1 : 0.55)
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: AppModel
    @State private var confirmForget = false
    var body: some View {
        Form {
            Section {
                Toggle(isOn: .init(get: { m.isOn }, set: { _ in m.toggle() })) { Text("Eye tracking"); Text(m.statusText) }
                ModePicker()
            }
            Section("Jump") {
                Toggle(isOn: $m.jumpOnNudge) { Text("Jump when I nudge the trackpad"); Text("Turn off to jump only with ⌃⌥Space.") }
            }
            Section("Hands-free clicking") {
                Picker("Click by", selection: .init(get: { m.handsFree }, set: { m.handsFree = $0; if $0 != .off { m.mode = .follow } })) {
                    Text("Trackpad only").tag(AppModel.HandsFree.off); Text("Resting my eyes on it").tag(AppModel.HandsFree.dwell); Text("A slow blink").tag(AppModel.HandsFree.blink)
                }
                if m.handsFree != .off && !m.canClick {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("macOS needs your approval before an app can click for you. Its warning is broad and lists far more than Saccade does: Saccade only clicks the mouse.").font(.callout).foregroundStyle(.secondary)
                        Text("In Privacy & Security, open System & App Protection Override, press +, and choose Saccade.").font(.callout).foregroundStyle(.secondary)
                        Button("Open System Settings", action: Pointer.requestClicking)
                    }
                }
            }
            Section("Accuracy") {
                LabeledContent("Typical distance from where I look", value: m.accuracyCM.map { String(format: "%.1f cm", $0) } ?? "–")
                Toggle(isOn: $m.learnFromClicks) { Text("Keep improving as I click"); Text("You look at what you click, so each click corrects small errors. \(m.profile?.learner.accepted ?? 0) learned so far.") }
                Toggle("Show where I'm looking", isOn: $m.showGaze)
                HStack { Button("Recalibrate", action: m.calibrate); Button("Delete my calibration", role: .destructive) { confirmForget = true } }
            }
            Section { Text("Everything runs on this Mac. Saccade has no network access. It stores measurements of your eyes, sometimes with thumbnail-sized eye images, only to recognise where you look.").font(.callout).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete your calibration?", isPresented: $confirmForget) { Button("Delete", role: .destructive, action: m.forgetMe) } message: { Text("You'll need to calibrate again to use Saccade.") }
    }
}

extension AppModel {
    var statusText: String {
        switch status {
        case .off: profile == nil ? "Not set up yet" : "Off. The camera is off too"
        case .starting: "Starting the camera…"
        case .tracking: "Following your eyes"
        case .noFace: "I can't see your face"
        case .problem(let m): m
        }
    }
    var statusIsProblem: Bool { switch status { case .noFace, .problem: true; default: false } }
}
