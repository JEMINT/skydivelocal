import AVFoundation
import Foundation
import Speech

public enum VoiceError: Error, CustomStringConvertible {
    case notAvailable, noLanguage(String), microphoneOff, noMicrophone
    public var description: String {
        switch self {
        case .notAvailable: return "voice needs macOS 26 or later"
        case .noLanguage(let l): return "macOS has no on-device speech recognition for \(l)"
        case .microphoneOff: return "Microphone permission is off: System Settings → Privacy & Security → Microphone"
        case .noMicrophone: return "no microphone found"
        }
    }
}

/// Speech to text with the recogniser built into macOS 26. It runs on this Mac: no audio is sent
/// anywhere or saved. One instance handles one press of the talk key.
@available(macOS 26.0, *)
public final class Transcriber: @unchecked Sendable {
    /// Called with everything heard so far, each time it changes.
    public var onPartial: (@Sendable (String) -> Void)?

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private var results: Task<String, Error>?
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var engine: AVAudioEngine?

    private init(locale: Locale) {
        transcriber = Self.make(locale)
        analyzer = SpeechAnalyzer(modules: [transcriber])
    }

    private static func make(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [],
                          reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    /// Finds the language and makes sure macOS has its speech model, which it downloads from Apple
    /// the first time. Call once at startup.
    public static func prepare(_ wanted: Locale = .current) async throws -> Locale {
        guard SpeechTranscriber.isAvailable else { throw VoiceError.notAvailable }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw VoiceError.noLanguage(wanted.identifier)
        }
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [make(locale)]) {
            try await install.downloadAndInstall()
        }
        return locale
    }

    private func collect() {
        results = Task { [transcriber, onPartial] in
            var settled = ""
            for try await r in transcriber.results {
                let text = String(r.text.characters)
                if r.isFinal { settled += text }
                onPartial?((r.isFinal ? settled : settled + text).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return settled.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Starts listening to the microphone.
    public static func listen(locale: Locale, onPartial: @escaping @Sendable (String) -> Void) async throws -> Transcriber {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw VoiceError.microphoneOff }
        let t = Transcriber(locale: locale)
        t.onPartial = onPartial
        t.collect()

        let engine = AVAudioEngine()
        let mic = engine.inputNode.outputFormat(forBus: 0)
        guard mic.sampleRate > 0, mic.channelCount > 0 else { throw VoiceError.noMicrophone }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t.transcriber]),
              let converter = AVAudioConverter(from: mic, to: format) else { throw VoiceError.notAvailable }
        converter.primeMethod = .none

        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream()
        t.feed = feed
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: mic) { buffer, _ in
            let room = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / mic.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
            var used = false
            converter.convert(to: out, error: nil) { _, status in
                if used { status.pointee = .noDataNow; return nil }
                used = true
                status.pointee = .haveData
                return buffer
            }
            if out.frameLength > 0 { feed.yield(AnalyzerInput(buffer: out)) }
        }
        engine.prepare()
        try engine.start()
        t.engine = engine
        try await t.analyzer.start(inputSequence: stream)
        return t
    }

    /// Stops the microphone and returns everything that was said.
    public func finish() async throws -> String {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        feed?.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await results?.value ?? ""
    }

    /// Transcribes a sound file, for tests and for trying voice without a microphone.
    public static func transcribe(file: URL, locale: Locale, onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let t = Transcriber(locale: locale)
        t.onPartial = onPartial
        t.collect()
        let audio = try AVAudioFile(forReading: file)
        if let end = try await t.analyzer.analyzeSequence(from: audio) { try await t.analyzer.finalizeAndFinish(through: end) }
        else { await t.analyzer.cancelAndFinishNow() }
        return try await t.results?.value ?? ""
    }
}
