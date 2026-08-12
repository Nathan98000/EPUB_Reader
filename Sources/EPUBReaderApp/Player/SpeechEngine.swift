import AVFoundation
import Foundation

/// Race-proof wrapper around AVSpeechSynthesizer.
///
/// Each utterance gets its own delegate object (`UtteranceSession`) holding an
/// **immutable** session ID; completion callbacks carry the ID captured when
/// the callback fired. Interruption invalidates the session *before*
/// `stopSpeaking`, so stale callbacks can never impersonate the current
/// utterance — this matters because on modern macOS `stopSpeaking(.immediate)`
/// delivers `didFinish` (not `didCancel`) for the interrupted utterance.
/// See docs/PLAYBACK-ROOT-CAUSES.md.
@MainActor
final class SpeechEngine {
    /// Fired when the utterance for `sessionID` finishes naturally.
    var onUtteranceFinished: ((_ sessionID: Int) -> Void)?
    /// Fired as the engine reaches each word of the current utterance.
    var onWordRange: ((_ sessionID: Int, _ range: NSRange) -> Void)?

    /// Per-utterance loudness (1.0 normal; the self-test harness uses 0).
    var utteranceVolume: Double = 1.0

    private var synthesizer = AVSpeechSynthesizer()
    private var currentSession: UtteranceSession?
    private var nextSessionID = 1

    /// True when a paused utterance can be resumed in place.
    var isPaused: Bool { synthesizer.isPaused }

    /// Interrupts anything in flight and speaks `text`.
    /// Returns the session ID that completion callbacks will carry.
    @discardableResult
    func speak(_ text: String, voice: AVSpeechSynthesisVoice?, rateMultiplier: Double) -> Int {
        interrupt()
        let id = nextSessionID
        nextSessionID += 1
        let session = UtteranceSession(
            id: id,
            onFinish: { [weak self] finishedID in self?.sessionFinished(id: finishedID) },
            onWord: { [weak self] wordID, range in self?.sessionWordRange(id: wordID, range: range) }
        )
        currentSession = session
        synthesizer.delegate = session

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = Self.engineRate(forMultiplier: rateMultiplier)
        utterance.postUtteranceDelay = 0
        utterance.volume = Float(utteranceVolume)
        synthesizer.speak(utterance)
        return id
    }

    func pause() {
        synthesizer.pauseSpeaking(at: .immediate)
    }

    /// Resumes a paused utterance in place. Returns false when there is
    /// nothing resumable (caller should restart the sentence).
    func resume() -> Bool {
        synthesizer.isPaused && synthesizer.continueSpeaking()
    }

    /// Stops speech and discards the current session.
    func stop() {
        interrupt()
    }

    /// Invalidates the current session *before* touching the synthesizer, so
    /// its trailing didFinish/didCancel callbacks are provably stale. If the
    /// synthesizer was paused, it is replaced outright — a paused synthesizer
    /// can behave unpredictably for subsequent utterances.
    private func interrupt() {
        currentSession = nil
        synthesizer.delegate = nil
        let wasPaused = synthesizer.isPaused
        synthesizer.stopSpeaking(at: .immediate)
        if wasPaused {
            synthesizer = AVSpeechSynthesizer()
        }
    }

    /// Called by sessions; `id` is immutable per session so staleness is exact.
    fileprivate func sessionFinished(id: Int) {
        guard currentSession?.id == id else { return }
        currentSession = nil
        onUtteranceFinished?(id)
    }

    fileprivate func sessionWordRange(id: Int, range: NSRange) {
        guard currentSession?.id == id else { return }
        onWordRange?(id, range)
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

/// Delegate for exactly one utterance. The ID is immutable; callbacks capture
/// it at fire time, so late delivery cannot read newer engine state.
private final class UtteranceSession: NSObject, AVSpeechSynthesizerDelegate {
    // Staleness is decided solely by the engine comparing this immutable id
    // against its current session — no mutable state lives here.
    let id: Int
    private let onFinish: @MainActor (Int) -> Void
    private let onWord: @MainActor (Int, NSRange) -> Void

    init(id: Int, onFinish: @escaping @MainActor (Int) -> Void, onWord: @escaping @MainActor (Int, NSRange) -> Void) {
        self.id = id
        self.onFinish = onFinish
        self.onWord = onWord
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = self.id
        let onFinish = self.onFinish
        Task { @MainActor in onFinish(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        // Cancellation is always engine-initiated; never advances playback.
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        let id = self.id
        let onWord = self.onWord
        Task { @MainActor in onWord(id, characterRange) }
    }
}
