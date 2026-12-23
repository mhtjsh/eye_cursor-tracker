#if !APPSTORE
import VoiceCore
import AVFoundation
import CoreMedia
import Speech

public enum VoiceError: LocalizedError {
    case unsupported, noMicrophone
    public var errorDescription: String? { self == .unsupported ? "Voice control needs macOS 26 or later with an English speech model." : "No microphone found." }
}

/// Always-on, on-device recognition of short phrases. Audio is never stored and never leaves the Mac.
@available(macOS 26.0, *)
public final class VoiceListener: @unchecked Sendable {
    /// (phrase, isFinal). Called on an arbitrary queue.
    public var onPhrase: (@Sendable (String, Bool) -> Void)?
    public var onFailure: (@Sendable (Error) -> Void)?
    private var analyzer: SpeechAnalyzer?, feed: AsyncStream<AnalyzerInput>.Continuation?, tasks: [Task<Void, Never>] = []
    private var format: AVAudioFormat?, converter: AVAudioConverter?
    private let engine = AVAudioEngine()
    public init() {}

    static func bestLocale() async -> Locale? {
        let installed = await SpeechTranscriber.installedLocales, supported = await SpeechTranscriber.supportedLocales
        let region = Locale.current.region?.identifier ?? "US"
        for pool in [installed, supported] { for id in ["en_\(region)", "en_US", "en_GB"] { if let l = pool.first(where: { $0.identifier == id }) { return l } } }
        return installed.first { $0.language.languageCode == .english }
    }

    /// Prepares recognition without opening the microphone.
    public func prepare(locale: Locale? = nil) async throws {
        var chosen = locale
        if chosen == nil { chosen = await Self.bestLocale() }
        guard SpeechTranscriber.isAvailable, let l = chosen else { throw VoiceError.unsupported }
        let t = SpeechTranscriber(locale: l, preset: .progressiveTranscription)
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await install.downloadAndInstall() }
        _ = try await AssetInventory.reserve(locale: l)
        let a = SpeechAnalyzer(modules: [t]), c = AnalysisContext()
        c.contextualStrings = [.general: CommandParser.vocabulary]
        try await a.setContext(c)
        format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(100))
        analyzer = a; feed = continuation
        tasks.append(Task { [weak self] in
            do { for try await r in t.results { self?.onPhrase?(String(r.text.characters), r.isFinal) } } catch { if !(error is CancellationError) { self?.onFailure?(error) } }
        })
        try await a.start(inputSequence: stream)
    }

    public func push(_ b: AVAudioPCMBuffer) {
        guard let format, let feed else { return }
        if b.format == format { feed.yield(AnalyzerInput(buffer: b)); return }
        if converter?.inputFormat != b.format { converter = AVAudioConverter(from: b.format, to: format); converter?.primeMethod = .none }
        guard let converter, let o = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * format.sampleRate / b.format.sampleRate) + 32) else { return }
        var used = false
        converter.convert(to: o, error: nil) { _, s in if used { s.pointee = .noDataNow; return nil }; used = true; s.pointee = .haveData; return b }
        if o.frameLength > 0 { feed.yield(AnalyzerInput(buffer: o)) }
    }

    public func startMicrophone() throws {
        let f = engine.inputNode.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0 else { throw VoiceError.noMicrophone }
        engine.inputNode.removeTap(onBus: 0)
        engine.inputNode.installTap(onBus: 0, bufferSize: 1600, format: f) { [weak self] b, _ in self?.push(b) }
        engine.prepare(); try engine.start()
    }

    public func stop() {
        if engine.isRunning { engine.stop() }
        feed?.finish(); feed = nil; tasks.forEach { $0.cancel() }; tasks = []
        let a = analyzer; analyzer = nil; Task { await a?.cancelAndFinishNow() }
    }
}
#endif
