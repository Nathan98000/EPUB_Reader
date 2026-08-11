import AVFoundation
import Foundation

/// Thin wrapper around AVSpeechSynthesizer: speaks one sentence at a time and
/// reports completion. All synthesis is local; nothing leaves the machine.
@MainActor
final class SpeechEngine: NSObject, AVSpeechSynthesizerDelegate {
    /// Called when an utterance finishes naturally (not when cancelled),
    /// with the token passed to `speak`. Callers should ignore stale tokens.
    var onUtteranceFinished: ((Int) -> Void)?
    /// Called as the engine reaches each word (utterance-relative UTF-16 range).
    var onWordRange: ((NSRange) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var currentToken = 0

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    var isPaused: Bool { synthesizer.isPaused }

    func speak(_ text: String, voice: AVSpeechSynthesisVoice?, rateMultiplier: Double, token: Int) {
        stop()
        currentToken = token
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = Self.engineRate(forMultiplier: rateMultiplier)
        utterance.postUtteranceDelay = 0
        synthesizer.speak(utterance)
    }

    func pause() {
        synthesizer.pauseSpeaking(at: .immediate)
    }

    /// Resumes a paused utterance. Returns false if there was nothing to resume
    /// (the caller should restart the sentence instead).
    func resume() -> Bool {
        synthesizer.isPaused && synthesizer.continueSpeaking()
    }

    func stop() {
        currentToken = -1
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// Maps a user-facing 0.5×–4.0× multiplier onto AVSpeechUtterance's
    /// non-linear 0–1 rate scale, where 0.5 is normal speed and 1.0 is maximum.
    static func engineRate(forMultiplier multiplier: Double) -> Float {
        let m = min(4.0, max(0.5, multiplier))
        if m <= 1.0 {
            // 0.5× → 0.25, 1.0× → 0.5 (the engine treats <0.5 roughly linearly)
            return Float(AVSpeechUtteranceDefaultSpeechRate) * Float(m)
        }
        // 1×..4× → 0.5..1.0
        let fraction = (m - 1.0) / 3.0
        return Float(AVSpeechUtteranceDefaultSpeechRate) + Float(fraction) * (AVSpeechUtteranceMaximumSpeechRate - AVSpeechUtteranceDefaultSpeechRate)
    }

    /// All voices for display, best quality first, English/system-language first.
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
    /// Returns the voice and whether a fallback occurred.
    static func resolveVoice(identifier: String?) -> (voice: AVSpeechSynthesisVoice?, didFallBack: Bool) {
        if let identifier, let voice = AVSpeechSynthesisVoice(identifier: identifier) {
            return (voice, false)
        }
        let fallback = AVSpeechSynthesisVoice(language: nil)
        return (fallback, identifier != nil)
    }

    // MARK: - AVSpeechSynthesizerDelegate
    // Delegate callbacks can arrive off the main actor; hop explicitly.

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.onUtteranceFinished?(self.currentToken)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        // Cancellation is always initiated by us; no advance.
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.onWordRange?(characterRange)
        }
    }
}
