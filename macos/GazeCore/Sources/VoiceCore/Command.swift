import Foundation

/// Everything that can be asked for out loud.
public enum VoiceCommand: Equatable, Sendable {
    public enum Window: String, Sendable { case close, minimize, enlarge, restore, fullScreen, leftHalf, rightHalf }
    public enum Click: String, Sendable { case left, double, right }
    public enum Scroll: String, Sendable { case up, down, top, bottom, keepUp, keepDown }
    public enum Key: String, Sendable, CaseIterable {
        case enter, escape, delete, tab, space, undo, redo, copy, paste, cut, selectAll, save, find, newTab, closeTab, nextTab, previousTab, back, forward, refresh, nextWindow, up, down, left, right, playPause
    }
    case window(Window), click(Click), clickNamed(String), number(Int), showNumbers, hideNumbers
    case scroll(Scroll), key(Key), type(String), openApp(String)
    case dictate, stop, sleep, wake, recenter, help, track(Bool)
}

/// Turns a finished phrase into a command. A phrase counts only if ALL of it is a command, so talking near the
/// Mac ("we should close the deal") does nothing.
public enum CommandParser {
    private static let fixed: [String: VoiceCommand] = {
        var m: [String: VoiceCommand] = [:]
        func add(_ c: VoiceCommand, _ s: String...) { for k in s { m[k] = c } }
        add(.window(.close), "close", "close window", "close this", "close it", "close the window", "close this window")
        add(.window(.minimize), "minimize", "minimize window", "minimize this", "minimize it", "minimize the window", "minimize this window", "hide this")
        add(.window(.enlarge), "enlarge", "enlarge window", "enlarge this", "enlarge it", "enlarge the window", "enlarge this window", "in large", "and large", "maximize", "maximize window", "maximize this", "maximize it", "bigger", "make it bigger", "make this bigger", "fill the screen", "fill screen")
        add(.window(.restore), "restore", "restore window", "smaller", "make it smaller", "make this smaller", "normal size", "bring it back")
        add(.window(.fullScreen), "full screen", "fullscreen", "exit full screen", "exit fullscreen")
        add(.window(.leftHalf), "left half", "move left", "window left"); add(.window(.rightHalf), "right half", "move right", "window right")
        add(.click(.left), "click", "tap", "click it", "click this", "click here", "select", "press it", "clique")
        add(.click(.double), "double click", "double tap", "open this", "open it"); add(.click(.right), "right click", "context menu")
        add(.showNumbers, "show numbers", "numbers", "show number", "number"); add(.hideNumbers, "hide numbers", "hide number", "clear numbers")
        add(.scroll(.down), "scroll down", "down more", "page down"); add(.scroll(.up), "scroll up", "page up")
        add(.scroll(.keepDown), "keep scrolling", "keep scrolling down", "start scrolling"); add(.scroll(.keepUp), "keep scrolling up")
        add(.scroll(.top), "scroll to top", "go to top", "scroll to the top", "go to the top"); add(.scroll(.bottom), "scroll to bottom", "go to bottom", "scroll to the bottom", "go to the bottom")
        add(.key(.enter), "enter", "press enter", "hit enter", "return", "press return", "send it", "submit"); add(.key(.escape), "escape", "press escape", "cancel", "dismiss")
        add(.key(.delete), "delete", "backspace", "delete that"); add(.key(.tab), "tab", "press tab", "next field"); add(.key(.space), "space", "press space")
        add(.key(.undo), "undo", "undo that"); add(.key(.redo), "redo", "redo that"); add(.key(.copy), "copy", "copy that", "copy this"); add(.key(.paste), "paste", "paste that", "paste it"); add(.key(.cut), "cut", "cut that")
        add(.key(.selectAll), "select all"); add(.key(.save), "save", "save it", "save this"); add(.key(.find), "find", "search page")
        add(.key(.newTab), "new tab", "open new tab"); add(.key(.closeTab), "close tab", "close this tab", "close the tab"); add(.key(.nextTab), "next tab"); add(.key(.previousTab), "previous tab", "last tab")
        add(.key(.back), "go back", "back"); add(.key(.forward), "go forward", "forward"); add(.key(.refresh), "refresh", "reload", "refresh page"); add(.key(.nextWindow), "next window", "switch window")
        add(.key(.up), "up", "arrow up", "press up"); add(.key(.down), "down", "arrow down", "press down"); add(.key(.left), "left", "arrow left", "press left"); add(.key(.right), "right", "arrow right", "press right")
        add(.key(.playPause), "play", "pause", "play video", "pause video")
        add(.dictate, "dictate", "start dictating", "start dictation", "dictation", "take dictation"); add(.stop, "stop", "stop scrolling", "stop that")
        add(.sleep, "stop listening", "go to sleep", "sleep now", "pause listening"); add(.wake, "start listening", "wake up", "listen", "resume listening")
        add(.recenter, "recenter", "re center", "center", "center my eyes", "fix my eyes", "realign"); add(.track(true), "start tracking", "eyes on", "track my eyes"); add(.track(false), "stop tracking", "eyes off"); add(.help, "help", "show commands", "what can i say", "commands")
        return m
    }()
    private static let digits: [String: Int] = {
        let w = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        var m = Dictionary(uniqueKeysWithValues: w.enumerated().map { ($1, $0) })
        for (i, t) in ["twenty", "thirty", "forty", "fifty", "sixty"].enumerated() { m[t] = (i + 2) * 10; for u in 1...9 { m["\(t) \(w[u])"] = (i + 2) * 10 + u } }
        m["won"] = 1; m["to"] = 2; m["too"] = 2; m["for"] = 4; m["ate"] = 8 // what recognisers write when a lone number is spoken
        return m
    }()
    /// Words worth telling the recogniser about in advance.
    public static var vocabulary: [String] { fixed.keys.sorted() + ["type", "open", "click"] }

    static func normalize(_ s: String) -> String {
        let spelling = ["minimise": "minimize", "maximise": "maximize", "centre": "center", "recentre": "recenter", "okay": "ok"]
        let words = s.lowercased().replacingOccurrences(of: "-", with: " ").components(separatedBy: CharacterSet.alphanumerics.union(.init(charactersIn: "'+#&")).inverted).filter { !$0.isEmpty }.map { spelling[$0] ?? $0 }
        return words.joined(separator: " ")
    }

    /// `numbersShown`: a bare number is a command only while number labels are on screen.
    public static func parse(_ phrase: String, numbersShown: Bool = false) -> VoiceCommand? {
        var t = normalize(phrase)
        for p in ["please ", "saccade ", "hey ", "ok "] where t.hasPrefix(p) { t.removeFirst(p.count) }
        if t.hasSuffix(" please") { t.removeLast(7) }
        func number(_ s: String) -> Int? { Int(s) ?? digits[s] }
        if numbersShown { let n = t.hasPrefix("click ") ? String(t.dropFirst(6)) : t.hasPrefix("number ") ? String(t.dropFirst(7)) : t; if let v = number(n), v > 0 { return .number(v) } }
        if let c = fixed[t] { return c }
        func rest(_ p: String...) -> String? { for k in p where t.hasPrefix(k + " ") { let r = String(t.dropFirst(k.count + 1)); if !r.isEmpty { return r } }; return nil }
        // Typed text keeps the capitals and punctuation the recogniser heard.
        if rest("type", "write") != nil, let r = phrase.range(of: #"^\W*(please\s+)?(type|write)\b[\s,.:]*"#, options: [.regularExpression, .caseInsensitive]) {
            let s = String(phrase[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines); return s.isEmpty ? nil : .type(s)
        }
        if let n = rest("click on", "click the", "click", "press the", "press", "tap on", "tap"), n.split(separator: " ").count <= 5 {
            var name = n.hasPrefix("the ") ? String(n.dropFirst(4)) : n
            for w in [" button", " link", " icon", " tab", " menu"] where name.hasSuffix(w) { name.removeLast(w.count) }
            return .clickNamed(name)
        }
        if let a = rest("open", "switch to", "launch", "go to"), a.split(separator: " ").count <= 3 { return .openApp(a) }
        return nil
    }

    /// Commands that could be the start of a longer one ("click" → "click Save") or that lose something if misheard wait longer.
    public static func isSafeEarly(_ c: VoiceCommand) -> Bool {
        switch c {
        case .scroll, .stop, .number, .showNumbers, .hideNumbers, .window(.minimize), .window(.enlarge), .wake: true
        default: false
        }
    }
}

/// Finds the on-screen item a spoken name refers to.
public enum NameMatcher {
    /// 0 = unrelated, 1 = exact.
    public static func score(spoken: String, label: String) -> Double {
        let a = CommandParser.normalize(spoken), b = CommandParser.normalize(label)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b || a.replacingOccurrences(of: " ", with: "") == b.replacingOccurrences(of: " ", with: "") { return 1 }
        let x = a.split(separator: " "), y = b.split(separator: " ")
        if b.hasPrefix(a + " ") { return 0.9 - min(Double(y.count - x.count) * 0.02, 0.2) }
        let hit = x.filter { w in y.contains { $0 == w || ($0.count > 4 && w.count > 4 && distance(w, $0) <= 1) } }.count
        return hit == x.count ? 0.75 - min(Double(y.count - x.count) * 0.02, 0.25) : 0
    }
    static func distance(_ a: Substring, _ b: Substring) -> Int {
        let a = Array(a), b = Array(b); var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty { var last = row[0]; row[0] = i
            for j in 1...max(b.count, 1) where !b.isEmpty { let t = row[j]; row[j] = min(row[j] + 1, row[j - 1] + 1, last + (a[i - 1] == b[j - 1] ? 0 : 1)); last = t } }
        return row[b.count]
    }
}
