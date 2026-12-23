import AppKit
import Carbon.HIToolbox
import simd

/// Cursor access. Moving and watching need no permission; only synthetic clicks do.
enum Pointer {
    static var location: CGPoint { CGEvent(source: nil)?.location ?? .zero }
    static var moveCount: UInt32 { CGEventSource.counterForEventType(.hidSystemState, eventType: .mouseMoved) }
    static var clickCount: UInt32 { CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown) }
    static var buttonDown: Bool { [.left, .right, .center].contains { CGEventSource.buttonState(.hidSystemState, button: $0) } }

    static func warp(_ p: CGPoint) {
        CGWarpMouseCursorPosition(p)
        CGAssociateMouseAndMouseCursorPosition(1) // otherwise macOS ignores the trackpad for a moment afterwards
    }

    static var canClick: Bool { CGPreflightPostEventAccess() }
    static func requestClicking() {
        _ = CGRequestPostEventAccess() // lists Saccade in System Settings
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    static func click(_ p: CGPoint) {
        for t in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
    }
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
