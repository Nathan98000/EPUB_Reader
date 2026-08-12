import AVFoundation
import Foundation
import os

/// Race-proof wrapper around AVSpeechSynthesizer.
///
/// Empirically verified on macOS 26 (see docs/PLAYBACK-ROOT-CAUSES.md):
/// 1. `stopSpeaking(.immediate)` delivers `didFinish` — not `didCancel` —
///    for the interrupted utterance.
/// 2. That terminal callback is routinely delivered to the delegate that is
///    installed *after* the interruption (the delegate belongs to the
///    synthesizer, not the utterance), so delegate/session identity alone
///    cannot detect staleness.
///
/// Therefore every callback is validated against the **utterance object
/// itself**: a session only forwards callbacks whose utterance is the one it
/// created. Stale utterances can never impersonate the active one, no matter
/// when the OS delivers their callbacks.
@MainActor
final class SpeechEngine {
    /// Fired when the active utterance finishes naturally, with the playback
    /// generation supplied to `speak`.
    var onUtteranceFinished: ((_ generation: Int) -> Void)?
    /// Fired as the engine reaches each word of the active utterance.
    var onWordRange: ((_ generation: Int, _ range: NSRange) -> Void)?

    /// Per-utterance loudness (1.0 normal; the self-test harness uses 0).
    var utteranceVolume: Double = 1.0

    private var synthesizer = AVSpeechSynthesizer()
    private var currentSession: UtteranceSession?

    private static let log = Logger(subsystem: "org.epubreader.app", category: "engine")

    var isPaused: Bool { synthesizer.isPaused }

    /// Interrupts anything in flight and speaks `text` under `generation`.
    func speak(_ text: String, voice: AVSpeechSynthesisVoice?, rateMultiplier: Double, generation: Int) {
        interrupt()

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = Self.engineRate(forMultiplier: rateMultiplier)
        utterance.postUtteranceDelay = 0
        utterance.volume = Float(utteranceVolume)

        let session = UtteranceSession(
            generation: generation,
            utterance: utterance,
            onFinish: { [weak self] gen in
                Self.log.debug("didFinish gen=\(gen)")
                self?.onUtteranceFinished?(gen)
            },
            onWord: { [weak self] gen, range in
                self?.onWordRange?(gen, range)
            }
        )
        currentSession = session
        synthesizer.delegate = session
        Self.log.debug("speak gen=\(generation) chars=\(text.count)")
        synthesizer.speak(utterance)
    }

    func pause() {
        Self.log.debug("pause")
        synthesizer.pauseSpeaking(at: .immediate)
    }

    /// Resumes a paused utterance in place. Returns false when there is
    /// nothing resumable (caller should restart the sentence).
    func resume() -> Bool {
        let resumed = synthesizer.isPaused && synthesizer.continueSpeaking()
        Self.log.debug("resume -> \(resumed)")
        return resumed
    }

    /// Stops speech and discards the current session.
    func stop() {
        Self.log.debug("stop")
        interrupt()
    }

    /// Detaches the current session before touching the synthesizer. A paused
    /// synthesizer is replaced outright — it can behave unpredictably for
    /// subsequent utterances.
    private func interrupt() {
        currentSession?.detach()
        currentSession = nil
        synthesizer.delegate = nil
        let wasPaused = synthesizer.isPaused
        synthesizer.stopSpeaking(at: .immediate)
        if wasPaused {
            synthesizer = AVSpeechSynthesizer()
        }
    }

    // MARK: - Rate mapping

    /// Maps a user-facing 0.5×–4.0× multiplier onto AVSpeechUtterance's
    /// non-linear 0–1 rate scale, where 0.5 is normal speed and 1.0 is maximum.
    static func engineRate(forMultiplier multiplier: Double) -> Float {
        let m = min(4.0, max(0.5, multiplier))
        if m <= 1.0 {
            return Float(AVSpeechUtteranceDefaultSpeechRate) * Float(m)
        }
        let fraction = (m - 1.0) / 3.0
        return Float(AVSpeechUtteranceDefaultSpeechRate) + Float(fraction) * (AVSpeechUtteranceMaximumSpeechRate - AVSpeechUtteranceDefaultSpeechRate)
    }

    // MARK: - Voices

    /// All voices for display, preferred language and best quality first.
    static func availableVoices() -> [AVSpeechSynthesisVoice] {
        let preferred = Locale.current.language.languageCode?.identifier ?? "en"
        return AVSpeechSynthesisVoice.speechVoices().sorted { a, b in
            let aPreferred = a.language.hasPrefix(preferred)
            let bPreferred = b.language.hasPrefix(preferred)
            if aPreferred != bPreferred { return aPreferred }
            if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
            return a.name < b.name
        }
    }

    /// Resolves the stored identifier, falling back to the best default voice.
    static func resolveVoice(identifier: String?) -> (voice: AVSpeechSynthesisVoice?, didFallBack: Bool) {
        if let identifier, let voice = AVSpeechSynthesisVoice(identifier: identifier) {
            return (voice, false)
        }
        return (AVSpeechSynthesisVoice(language: nil), identifier != nil)
    }
}

/// Delegate for exactly one utterance. Callbacks are forwarded only when
/// BOTH hold: the session is still attached (not superseded) AND the
/// callback's utterance is this session's own utterance object. The second
/// check is load-bearing: the synthesizer delivers cancelled utterances'
/// didFinish to whichever delegate is installed at delivery time.
private final class UtteranceSession: NSObject, AVSpeechSynthesizerDelegate {
    nonisolated let generation: Int
    /// Identity of the one utterance this session owns; compared in the
    /// nonisolated callback context (ObjectIdentifier is Sendable).
    private nonisolated let utteranceID: ObjectIdentifier
    private let onFinish: @MainActor (Int) -> Void
    private let onWord: @MainActor (Int, NSRange) -> Void
    /// Read and written exclusively on the main actor (detach() and the
    /// callback Tasks); nonisolated(unsafe) only silences the NSObject
    /// Sendable-inference warning.
    private nonisolated(unsafe) var attached = true

    private static let log = Logger(subsystem: "org.epubreader.app", category: "engine")

    init(
        generation: Int,
        utterance: AVSpeechUtterance,
        onFinish: @escaping @MainActor (Int) -> Void,
        onWord: @escaping @MainActor (Int, NSRange) -> Void
    ) {
        self.generation = generation
        self.utteranceID = ObjectIdentifier(utterance)
        self.onFinish = onFinish
        self.onWord = onWord
    }

    func detach() {
        attached = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let isOwnUtterance = ObjectIdentifier(utterance) == utteranceID
        let gen = generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.attached, isOwnUtterance else {
                Self.log.debug("drop stale didFinish (session gen=\(gen), foreignUtterance=\(!isOwnUtterance))")
                return
            }
            self.attached = false
            self.onFinish(gen)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        // Cancellation is always engine-initiated; never advances playback.
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        let isOwnUtterance = ObjectIdentifier(utterance) == utteranceID
        let gen = generation
        Task { @MainActor [weak self] in
            guard let self, self.attached, isOwnUtterance else { return }
            self.onWord(gen, characterRange)
        }
    }
}
