import AppKit
import Carbon.HIToolbox
import os
import simd

enum Log { static let gaze = Logger(subsystem: "io.github.mhtjsh.saccade", category: "gaze"), voice = Logger(subsystem: "io.github.mhtjsh.saccade", category: "voice") }

/// Cursor access. Moving and watching need no permission; only synthetic clicks do.
enum Pointer {
    static var location: CGPoint { CGEvent(source: nil)?.location ?? .zero }
    static var moveCount: UInt32 { CGEventSource.counterForEventType(.hidSystemState, eventType: .mouseMoved) }
    static var clickCount: UInt32 { CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown) }
    static var buttonDown: Bool { [.left, .right, .center].contains { CGEventSource.buttonState(.hidSystemState, button: $0) } }

    /// By default macOS ignores the real mouse and trackpad for 0.25 s after software moves the cursor.
    /// With an app that moves it often, that would swallow the person's own clicks.
    private static let source: CGEventSource? = {
        for state in [CGEventSourceStateID.combinedSessionState, .hidSystemState] { CGEventSource(stateID: state)?.localEventsSuppressionInterval = 0 }
        let s = CGEventSource(stateID: .hidSystemState); s?.localEventsSuppressionInterval = 0
        let all: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
        s?.setLocalEventsFilterDuringSuppressionState(all, state: .eventSuppressionStateSuppressionInterval)
        return s
    }()

    static func warp(_ p: CGPoint) {
        _ = source
        CGWarpMouseCursorPosition(p)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    #if APPSTORE
    static let offersClicking = false, canClick = false
    static func requestClicking() {}
    static func click(_ p: CGPoint) {}
    #else
    static let offersClicking = true
    static var canClick: Bool { AXIsProcessTrusted() }
    static func requestClicking() {
        // Both calls list Saccade in System Settings; macOS versions differ in which one counts.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary); _ = CGRequestPostEventAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    /// A complete click, the way hardware sends it: arrive, press, short pause, release.
    static func click(_ p: CGPoint, right: Bool = false, count: Int = 1) {
        func post(_ t: CGEventType, _ n: Int = 1) {
            guard let e = CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: p, mouseButton: right ? .right : .left) else { return }
            if t != .mouseMoved { e.setIntegerValueField(.mouseEventClickState, value: Int64(n)) } // many apps ignore clicks without a count
            e.post(tap: .cghidEventTap)
        }
        warp(p); post(.mouseMoved) // lets buttons and web pages notice the pointer first
        for n in 1...count {
            let t = 0.03 + Double(n - 1) * 0.12
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { post(right ? .rightMouseDown : .leftMouseDown, n) }
            DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.06) { post(right ? .rightMouseUp : .leftMouseUp, n) }
        }
    }
    #endif
}

enum Links {
    static let privacy = URL(string: "https://github.com/mhtjsh/eye_cursor-tracker/blob/Primary/PRIVACY.md")!
    static let help = URL(string: "https://github.com/mhtjsh/eye_cursor-tracker/issues")!
}

/// System-wide shortcuts through Carbon, which (unlike key monitoring) needs no permission and sees no other keys.
final class HotKeys {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var installed = false
    private var refs: [EventHotKeyRef?] = []

    func register(_ id: UInt32, key: Int, _ action: @escaping () -> Void) {
        if !Self.installed {
            Self.installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
                var h = EventHotKeyID()
                GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &h)
                HotKeys.actions[h.id]?()
                return noErr
            }, 1, &spec, nil, nil)
        }
        Self.actions[id] = action
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x5343_4144, id: id), GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
    }
}

struct Display: Equatable {
    var id: CGDirectDisplayID, frame: CGRect // global, top-left origin, points
    /// The display that carries the camera, or the main one.
    static var tracked: Display {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        let id = ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
        return Display(id: id, frame: CGDisplayBounds(id))
    }
    var screen: NSScreen? { NSScreen.screens.first { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == id } }
    var size: SIMD2<Float> { SIMD2(Float(frame.width), Float(frame.height)) }
    var pointsPerCM: Float { let mm = CGDisplayScreenSize(id).width; return mm > 0 ? Float(frame.width / mm * 10) : 50 }
    func global(_ p: SIMD2<Float>) -> CGPoint {
        CGPoint(x: frame.minX + min(max(CGFloat(p.x), 2), frame.width - 3), y: frame.minY + min(max(CGFloat(p.y), 2), frame.height - 3))
    }
    func local(_ p: CGPoint) -> SIMD2<Float> { SIMD2(Float(p.x - frame.minX), Float(p.y - frame.minY)) }
}
