#if !APPSTORE
import AppKit
import ApplicationServices
import VoiceCore

/// Reads and works other apps' controls through macOS Accessibility. Every call has a short time limit,
/// so a frozen app cannot freeze Saccade. Runs on its own queue, never on the main thread.
enum UI {
    static let queue = DispatchQueue(label: "saccade.ui", qos: .userInitiated)
    static var allowed: Bool { AXIsProcessTrusted() }

    struct Item: @unchecked Sendable { var element: AXUIElement, frame: CGRect, label: String }

    private static let system: AXUIElement = { let s = AXUIElementCreateSystemWide(); AXUIElementSetMessagingTimeout(s, 0.25); return s }()
    private static let roles: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXTab", "AXDisclosureTriangle", "AXDockItem", "AXSwitch", "AXSlider", "AXCell", "AXImage", "AXRow"]
    /// These are worth clicking only when they say they can be pressed.
    private static let weak: Set<String> = ["AXImage", "AXCell", "AXRow", "AXStaticText", "AXGroup"]

    static func value<T>(_ e: AXUIElement, _ a: String) -> T? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v as? T : nil }
    private static func element(_ e: AXUIElement, _ a: String) -> AXUIElement? {
        var v: CFTypeRef?; guard AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }; return (v as! AXUIElement)
    }
    static func frame(_ e: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?, pt = CGPoint.zero, sz = CGSize.zero
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &p) == .success, AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &s) == .success, let p, let s,
              AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }
    private static func canPress(_ e: AXUIElement) -> Bool { var n: CFArray?; return AXUIElementCopyActionNames(e, &n) == .success && ((n as? [String])?.contains(kAXPressAction) ?? false) }
    private static func label(_ e: AXUIElement) -> String {
        for a in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute] { if let s: String = value(e, a), !s.trimmingCharacters(in: .whitespaces).isEmpty { return s } }
        if let r: String = value(e, kAXRoleAttribute), r == "AXStaticText", let s: String = value(e, kAXValueAttribute) { return s }
        if let kids: [AXUIElement] = value(e, kAXChildrenAttribute) { for k in kids.prefix(3) { if let s: String = value(k, kAXTitleAttribute) ?? value(k, kAXValueAttribute), !s.isEmpty { return s } } }
        return ""
    }
    private static func clickable(_ e: AXUIElement, role: String) -> Bool { weak.contains(role) ? canPress(e) : roles.contains(role) }

    /// The control under a point, looking outwards from the deepest element.
    private static func control(at p: CGPoint) -> Item? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success, var e = hit else { return nil }
        for _ in 0..<5 {
            if let r: String = value(e, kAXRoleAttribute), clickable(e, role: r), let f = frame(e), f.width > 3, f.height > 3, f.width * f.height < 220_000 { return Item(element: e, frame: f, label: "") }
            guard let up = element(e, kAXParentAttribute) else { return nil }
            e = up
        }
        return nil
    }

    /// The control closest to `p`, or nil if there is none within `reach`. Probes rings of points rather than walking
    /// the whole app, so it stays quick in huge web pages.
    static func nearest(to p: CGPoint, reach: CGFloat) -> Item? {
        let deadline = Date().addingTimeInterval(0.35); var best: (Item, CGFloat)?
        func distance(_ f: CGRect) -> CGFloat { hypot(max(f.minX - p.x, 0, p.x - f.maxX), max(f.minY - p.y, 0, p.y - f.maxY)) }
        for r in stride(from: CGFloat(0), through: reach, by: max(reach / 5, 12)) {
            if let b = best, b.1 < r - 4 { break }
            let n = r == 0 ? 1 : 8 + Int(r / 24)
            for k in 0..<n where Date() < deadline {
                let a = 2 * .pi * CGFloat(k) / CGFloat(n), q = CGPoint(x: p.x + r * cos(a), y: p.y + r * sin(a))
                if let i = control(at: q) { let d = distance(i.frame); if d <= reach, d < best?.1 ?? .infinity { best = (i, d) } }
            }
        }
        return best?.0
    }

    // MARK: Windows

    private static func app() -> AXUIElement? { NSWorkspace.shared.frontmostApplication.map { let a = AXUIElementCreateApplication($0.processIdentifier); AXUIElementSetMessagingTimeout(a, 0.4); return a } }

    /// The window the person means: the focused one if they're looking at it, otherwise the one under their eyes.
    static func window(at p: CGPoint) -> AXUIElement? {
        let focused = app().flatMap { element($0, kAXFocusedWindowAttribute) ?? element($0, kAXMainWindowAttribute) }
        if let w = focused, let f = frame(w), f.insetBy(dx: -40, dy: -40).contains(p) { return w }
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success, let e = hit {
            if let r: String = value(e, kAXRoleAttribute), r == kAXWindowRole { return e }
            if let w = element(e, kAXWindowAttribute) { return w }
        }
        return focused
    }

    private static var before: [CFHashCode: CGRect] = [:]

    /// `area` is the usable part of the screen in top-left coordinates. Returns false if the window refused.
    static func perform(_ a: VoiceCommand.Window, on w: AXUIElement, area: CGRect) -> Bool {
        func set(_ r: CGRect) -> Bool {
            var p = r.origin, s = r.size; guard let pv = AXValueCreate(.cgPoint, &p), let sv = AXValueCreate(.cgSize, &s) else { return false }
            // Size, move, size: a window may refuse to grow until it has room.
            AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
            let moved = AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv) == .success
            return AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv) == .success && moved
        }
        func press(_ b: String) -> Bool { element(w, b).map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false }
        func resize(_ r: CGRect) -> Bool { if let f = frame(w), before[CFHash(w)] == nil { before[CFHash(w)] = f }; return set(r) }
        let full: Bool = value(w, "AXFullScreen") ?? false
        switch a {
        case .close: return press(kAXCloseButtonAttribute)
        case .minimize: return AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success || press(kAXMinimizeButtonAttribute)
        case .enlarge: return resize(area)
        case .leftHalf: return resize(CGRect(x: area.minX, y: area.minY, width: area.width / 2, height: area.height))
        case .rightHalf: return resize(CGRect(x: area.midX, y: area.minY, width: area.width / 2, height: area.height))
        case .fullScreen: return AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, (full ? kCFBooleanFalse : kCFBooleanTrue)!) == .success
        case .restore:
            if full { return AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, kCFBooleanFalse) == .success }
            if let f = before.removeValue(forKey: CFHash(w)) { return set(f) }
            return set(area.insetBy(dx: area.width * 0.15, dy: area.height * 0.12))
        }
    }

    /// "Restore" when nothing is in front: bring back the most recent minimised window of the current app.
    static func unminimize() -> Bool {
        guard let a = app(), let ws: [AXUIElement] = value(a, kAXWindowsAttribute) else { return false }
        for w in ws where (value(w, kAXMinimizedAttribute) as Bool?) == true { return AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success }
        return false
    }

    // MARK: Finding things by name or number

    /// Browsers and Electron apps only describe their pages when asked to.
    private static func wake(_ a: AXUIElement) {
        AXUIElementSetAttributeValue(a, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"].contains(id) {
            AXUIElementSetAttributeValue(a, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    /// Everything clickable in the front window (and its menu bar), visible on screen.
    static func controls(near p: CGPoint, seconds: Double = 1.2) -> [Item] {
        guard let a = app() else { return [] }
        wake(a)
        let end = Date().addingTimeInterval(seconds); var out: [Item] = [], seen = 0
        let screen = Display.tracked.frame
        var next: [AXUIElement] = [window(at: p), element(a, kAXMenuBarAttribute)].compactMap { $0 }
        while !next.isEmpty, Date() < end, seen < 4000 {
            var after: [AXUIElement] = []
            for e in next {
                guard Date() < end else { break }
                seen += 1
                let role: String = value(e, kAXRoleAttribute) ?? ""
                if let f = frame(e) {
                    if role != kAXMenuBarRole, f.width > 0, !f.intersects(screen) { continue } // scrolled away
                    if f.width > 5, f.height > 5, f.width * f.height < 220_000, screen.contains(CGPoint(x: f.midX, y: f.midY)), clickable(e, role: role) { out.append(Item(element: e, frame: f, label: label(e))) }
                }
                if role == "AXMenuBarItem" { continue } // closed menus
                if let kids: [AXUIElement] = value(e, "AXVisibleChildren") ?? value(e, kAXChildrenAttribute) { after += kids.prefix(400) }
            }
            next = after
        }
        return out
    }

    /// Same name twice on screen? The one nearer the eyes wins.
    static func find(_ name: String, near p: CGPoint) -> Item? {
        let all = controls(near: p).map { i -> (Item, Double) in
            let s = NameMatcher.score(spoken: name, label: i.label), d = hypot(i.frame.midX - p.x, i.frame.midY - p.y)
            return (i, s <= 0 ? 0 : s - min(Double(d) / 12_000, 0.12))
        }
        return all.filter { $0.1 > 0.4 }.max { $0.1 < $1.1 }?.0
    }

    /// Labels for "show numbers", in reading order, without stacks of labels on nested controls.
    static func numbered(near p: CGPoint, limit: Int = 60) -> [Item] {
        var kept: [Item] = []
        for i in controls(near: p).sorted(by: { hypot($0.frame.midX - p.x, $0.frame.midY - p.y) < hypot($1.frame.midX - p.x, $1.frame.midY - p.y) }) {
            if kept.contains(where: { hypot($0.frame.midX - i.frame.midX, $0.frame.midY - i.frame.midY) < 14 }) { continue }
            kept.append(i); if kept.count == limit { break }
        }
        return kept.sorted { abs($0.frame.midY - $1.frame.midY) > 12 ? $0.frame.midY < $1.frame.midY : $0.frame.minX < $1.frame.minX }
    }
}

/// Keyboard and wheel input. Needs the same approval as clicking.
enum Keys {
    private static func post(_ code: Int, _ flags: CGEventFlags = []) {
        for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down); e?.flags = flags; e?.post(tap: .cghidEventTap) }
    }
    static func press(_ k: VoiceCommand.Key) {
        switch k {
        case .enter: post(36); case .escape: post(53); case .delete: post(51); case .tab: post(48); case .space, .playPause: post(49)
        case .undo: post(6, .maskCommand); case .redo: post(6, [.maskCommand, .maskShift]); case .copy: post(8, .maskCommand); case .paste: post(9, .maskCommand); case .cut: post(7, .maskCommand)
        case .selectAll: post(0, .maskCommand); case .save: post(1, .maskCommand); case .find: post(3, .maskCommand); case .newTab: post(17, .maskCommand); case .closeTab: post(13, .maskCommand)
        case .nextTab: post(48, .maskControl); case .previousTab: post(48, [.maskControl, .maskShift]); case .back: post(33, .maskCommand); case .forward: post(30, .maskCommand)
        case .refresh: post(15, .maskCommand); case .nextWindow: post(50, .maskCommand)
        case .up: post(126); case .down: post(125); case .left: post(123); case .right: post(124)
        }
    }
    static func toEdge(top: Bool) { post(top ? 126 : 125, .maskCommand) }
    static func type(_ s: String) {
        for part in stride(from: 0, to: s.utf16.count, by: 18).map({ Array(Array(s.utf16)[$0..<min($0 + 18, s.utf16.count)]) }) {
            for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down); e?.flags = []; e?.keyboardSetUnicodeString(stringLength: part.count, unicodeString: part); e?.post(tap: .cghidEventTap) }
        }
    }
    static func scroll(_ dy: Int32) { CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap) }
    /// The Globe key, which is what starts and stops OpenWhispr in its default setup.
    static func globe() {
        for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: down); e?.type = .flagsChanged; e?.flags = down ? .maskSecondaryFn : []; e?.post(tap: .cghidEventTap); usleep(40_000) }
    }
}
#endif
