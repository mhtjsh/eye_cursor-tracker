import Foundation

/// Turns the recogniser's changing guesses into commands, each exactly once and as early as is safe.
/// The recogniser keeps rewriting the current stretch of speech until it is final; one stretch can hold several commands.
public struct PhraseTracker: Sendable {
    public struct Hit: Equatable, Sendable { public var command: VoiceCommand, phrase: String }
    public var numbersShown = false
    private var text = "", changed: TimeInterval = 0, done = 0, typeUntil: TimeInterval = 0
    /// Last time any speech was heard; used to notice when dictation has ended.
    public private(set) var lastSpeech: TimeInterval = 0
    public init() {}

    public mutating func reset() { text = ""; done = 0 }

    public mutating func update(_ s: String, isFinal: Bool, now: TimeInterval) -> [Hit] {
        if s != text { text = s; changed = now }
        if !s.trimmingCharacters(in: .whitespaces).isEmpty { lastSpeech = now }
        guard isFinal else { return tick(now) }
        let p = Self.phrases(text)
        // "Type." … "Hello how are you?" can arrive as two stretches.
        if now < typeUntil, done == 0, !p.isEmpty { typeUntil = 0; reset(); return [Hit(command: .type(s.trimmingCharacters(in: .whitespaces)), phrase: s)] }
        let h = take(from: p) { _ in true }
        if let l = p.last, ["type", "write"].contains(CommandParser.normalize(l)) { typeUntil = now + 5 }
        reset(); return h
    }

    /// Call a few times a second: a guess that has stopped changing doesn't need to wait for the final version.
    public mutating func tick(_ now: TimeInterval) -> [Hit] {
        guard !text.isEmpty, now >= typeUntil else { return [] }
        let still = now - changed
        return take(from: Self.phrases(text)) { c in
            if case .type = c { return false }
            return still >= (CommandParser.isSafeEarly(c) ? 0.4 : 0.75)
        }
    }

    private mutating func take(from p: [String], when ready: (VoiceCommand) -> Bool) -> [Hit] {
        var hits: [Hit] = []
        while done < p.count {
            guard let c = CommandParser.parse(p[done], numbersShown: numbersShown) else { if done < p.count - 1 { done += 1; continue }; break }
            guard ready(c) else { break }
            hits.append(Hit(command: c, phrase: p[done])); done += 1
        }
        return hits
    }

    /// Splits on sentence ends, except that everything after "type" is text to type.
    static func phrases(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        for ch in s { cur.append(ch); if ".?!".contains(ch) { out.append(cur); cur = "" } }
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur) }
        out = out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains { $0.isLetter || $0.isNumber } }
        if let i = out.firstIndex(where: { let n = CommandParser.normalize($0); return n == "type" || n == "write" || n.hasPrefix("type ") || n.hasPrefix("write ") }), i < out.count - 1 {
            out = Array(out[..<i]) + [out[i...].joined(separator: " ")]
        }
        return out
    }
}
