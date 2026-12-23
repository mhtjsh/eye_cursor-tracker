import GazeCore
import SwiftUI

@main struct SaccadeApp: App {
    @StateObject private var model = AppModel()
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra { MenuView().environmentObject(model) } label: { MenuBarIcon().environmentObject(model) }.menuBarExtraStyle(.window)
        Window("Saccade", id: "main") { MainView().environmentObject(model) }.windowResizability(.contentSize)
        #if !APPSTORE
        Window("What you can say", id: "commands") { CommandsView() }.windowResizability(.contentSize)
        #endif
    }
}

/// Lives as long as the app does, so it is also the place that can open the window on first launch.
struct MenuBarIcon: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Image(systemName: model.isOn ? (model.statusIsProblem ? "eye.trianglebadge.exclamationmark" : "eye.fill") : "eye.slash").accessibilityLabel("Saccade")
            .task { if model.profile == nil || model.cameraAccess != .authorized { show() } }
            .onReceive(NotificationCenter.default.publisher(for: Delegate.reopened)) { _ in show() }
            #if !APPSTORE
            .onReceive(NotificationCenter.default.publisher(for: Delegate.showCommands)) { _ in openWindow(id: "commands"); NSApp.activate() }
            #endif
    }
    private func show() { openWindow(id: "main"); NSApp.activate() }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        #if DEBUG
        if CommandLine.arguments.contains("--check-delete") { Snapshots.checkDelete() }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshots"), i + 1 < CommandLine.arguments.count { Snapshots.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])); exit(0) }
        #endif
    }
    static let reopened = Notification.Name("SaccadeReopened"), showCommands = Notification.Name("SaccadeCommands")
    /// Opening the app again from Finder or Spotlight shows the window.
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { NotificationCenter.default.post(name: Self.reopened, object: nil); return false }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}
