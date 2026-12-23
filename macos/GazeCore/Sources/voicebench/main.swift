import AVFoundation
import Foundation
import VoiceCore

// voicebench <locale> <wav>…   Plays recordings through the live listener in real time and reports what it understood and how fast.
setvbuf(stdout, nil, _IONBF, 0)
final class Log: @unchecked Sendable { let l = NSLock(); var t = PhraseTracker(), ended = Date(), hits: [(VoiceCommand, Double)] = [] }
@available(macOS 26, *) func run() async throws {
let log = Log(), v = VoiceListener()
log.t.numbersShown = true
v.onPhrase = { s, done in log.l.withLock { for h in log.t.update(s, isFinal: done, now: ProcessInfo.processInfo.systemUptime) { log.hits.append((h.command, Date().timeIntervalSince(log.ended))) } } }
Task.detached { while true { try await Task.sleep(for: .milliseconds(100)); log.l.withLock { for h in log.t.tick(ProcessInfo.processInfo.systemUptime) { log.hits.append((h.command, Date().timeIntervalSince(log.ended))) } } } }
v.onFailure = { print("failure", $0) }
try await v.prepare(locale: Locale(identifier: CommandLine.arguments[1]))
var ok = 0
for path in CommandLine.arguments.dropFirst(2) {
    let f = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    log.l.withLock { log.hits = [] }
    func chunk(_ n: AVAudioFrameCount) -> AVAudioPCMBuffer { AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n)! }
    while f.framePosition < f.length { let b = chunk(1600); try f.read(into: b, frameCount: 1600); v.push(b); try await Task.sleep(for: .milliseconds(100)) }
    log.l.withLock { log.ended = Date() }
    for _ in 0..<16 { let b = chunk(1600); b.frameLength = 1600; for i in 0..<1600 { b.floatChannelData![0][i] = Float.random(in: -0.0004...0.0004) }; v.push(b); try await Task.sleep(for: .milliseconds(100)) }
    log.l.withLock { if log.hits.count == 1 { ok += 1 }
        print("\((path as NSString).lastPathComponent)  → \(log.hits.isEmpty ? "NOTHING" : log.hits.map { "\($0.0) after \(String(format: "%.2f", $0.1))s" }.joined(separator: ", "))") }
}
print("understood \(ok)/\(CommandLine.arguments.count - 2)"); exit(0)
}
if #available(macOS 26, *) { try await run() } else { print("needs macOS 26") }
