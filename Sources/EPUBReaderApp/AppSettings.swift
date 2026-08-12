import Foundation
import EPUBCore
import Observation

enum HighlightMode: String, CaseIterable, Identifiable {
    case sentence, paragraph, off
    var id: String { rawValue }

    var label: String {
        switch self {
        case .sentence: "Sentence"
        case .paragraph: "Paragraph"
        case .off: "Off"
        }
    }
}

enum ReadingMode: String, CaseIterable, Identifiable {
    case continuous, paged
    var id: String { rawValue }

    var label: String {
        switch self {
        case .continuous: "Continuous"
        case .paged: "Paged"
        }
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// All user preferences, persisted to UserDefaults on change.
@Observable
final class AppSettings {
    var voiceIdentifier: String? { didSet { save() } }
    var speechRate: Double { didSet { save() } }
    var highlightMode: HighlightMode { didSet { save() } }
    var autoContinueChapters: Bool { didSet { save() } }
    var fontSize: Double { didSet { save() } }
    var readerWidth: Double { didSet { save() } }
    var appearance: AppearanceMode { didSet { save() } }
    var skipSettings: SkipSettings { didSet { save() } }
    /// Auto-Advance: when true, the reader keeps the narrated sentence
    /// visible automatically — scrolling in Continuous mode, turning pages in
    /// Paged mode. Viewport movement only; never affects playback.
    var autoAdvance: Bool { didSet { save() } }
    /// Whether displayed progress covers the whole spine or main content only.
    var progressScope: ProgressScope { didSet { save() } }
    var readingMode: ReadingMode { didSet { save() } }

    static let speedPresets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0, 4.0]

    private var suppressSave = true

    init() {
        let defaults = UserDefaults.standard
        voiceIdentifier = defaults.string(forKey: "voiceIdentifier")
        let rate = defaults.double(forKey: "speechRate")
        speechRate = rate == 0 ? 1.0 : min(4.0, max(0.5, rate))
        highlightMode = HighlightMode(rawValue: defaults.string(forKey: "highlightMode") ?? "") ?? .sentence
        autoContinueChapters = defaults.object(forKey: "autoContinueChapters") as? Bool ?? true
        let size = defaults.double(forKey: "fontSize")
        fontSize = size == 0 ? 18 : min(32, max(12, size))
        let width = defaults.double(forKey: "readerWidth")
        readerWidth = width == 0 ? 640 : min(900, max(440, width))
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        if let data = defaults.data(forKey: "skipSettings"),
           let decoded = try? JSONDecoder().decode(SkipSettings.self, from: data) {
            skipSettings = decoded
        } else {
            skipSettings = SkipSettings()
        }
        // "Auto-Advance" was previously named "Follow Narration"; migrate the
        // persisted value so existing users keep their preference.
        if let current = defaults.object(forKey: "autoAdvance") as? Bool {
            autoAdvance = current
        } else if let legacy = defaults.object(forKey: "followNarration") as? Bool {
            autoAdvance = legacy
            defaults.removeObject(forKey: "followNarration")
        } else {
            autoAdvance = true
        }
        readingMode = ReadingMode(rawValue: defaults.string(forKey: "readingMode") ?? "") ?? .continuous
        progressScope = ProgressScope(rawValue: defaults.string(forKey: "progressScope") ?? "") ?? .entireBook
        suppressSave = false
    }

    private func save() {
        guard !suppressSave else { return }
        let defaults = UserDefaults.standard
        defaults.set(voiceIdentifier, forKey: "voiceIdentifier")
        defaults.set(speechRate, forKey: "speechRate")
        defaults.set(highlightMode.rawValue, forKey: "highlightMode")
        defaults.set(autoContinueChapters, forKey: "autoContinueChapters")
        defaults.set(fontSize, forKey: "fontSize")
        defaults.set(readerWidth, forKey: "readerWidth")
        defaults.set(appearance.rawValue, forKey: "appearance")
        if let data = try? JSONEncoder().encode(skipSettings) {
            defaults.set(data, forKey: "skipSettings")
        }
        defaults.set(autoAdvance, forKey: "autoAdvance")
        defaults.set(readingMode.rawValue, forKey: "readingMode")
        defaults.set(progressScope.rawValue, forKey: "progressScope")
    }

    /// Keyboard speed stepping (⌘⇧. / ⌘⇧,): 0.1× increments, clamped to
    /// 0.5×–4.0×. Rate changes flow through the same debounced safe-restart
    /// path as the slider, so stepping during narration cannot skip ahead.
    func increaseSpeed() {
        speechRate = PlaybackSpeed.increased(from: speechRate)
    }

    func decreaseSpeed() {
        speechRate = PlaybackSpeed.decreased(from: speechRate)
    }
}
