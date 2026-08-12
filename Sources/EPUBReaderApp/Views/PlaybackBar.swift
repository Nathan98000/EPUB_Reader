import AVFoundation
import EPUBCore
import SwiftUI

/// Compact floating playback bar: transport, speed, voice, and extras.
struct PlaybackBar: View {
    let openBook: OpenBook
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player

    var body: some View {
        HStack(spacing: 16) {
            chapterInfo
            Spacer(minLength: 12)
            transport
            Spacer(minLength: 12)
            SpeedMenu()
            VoiceMenu()
            extrasMenu
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(.quaternary, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private var chapterInfo: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(currentChapterTitle)
                .font(.callout)
                .fontWeight(.medium)
                .lineLimit(1)
            Text(player.progress, format: .percent.precision(.fractionLength(0)))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(minWidth: 100, maxWidth: 220, alignment: .leading)
    }

    private var currentChapterTitle: String {
        guard let index = player.currentPosition?.chapterIndex,
              openBook.parsed.chapters.indices.contains(index) else { return "" }
        return openBook.parsed.chapters[index].title
    }

    private var transport: some View {
        HStack(spacing: 14) {
            Button("Previous Chapter", systemImage: "backward.end.fill", action: player.previousChapter)
                .help("Previous chapter (⌘←)")
                .imageScale(.medium)
            Button("Previous Sentence", systemImage: "backward.fill", action: player.previousSentence)
                .help("Previous sentence (←)")
                .imageScale(.large)
            Button(player.isPlaying ? "Pause" : "Play",
                   systemImage: player.isPlaying ? "pause.circle.fill" : "play.circle.fill",
                   action: player.togglePlayPause)
                .help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
                .font(.system(size: 34))
                .symbolRenderingMode(.hierarchical)
                .contentTransition(.symbolEffect(.replace))
            Button("Next Sentence", systemImage: "forward.fill", action: player.nextSentence)
                .help("Next sentence (→)")
                .imageScale(.large)
            Button("Next Chapter", systemImage: "forward.end.fill", action: player.nextChapter)
                .help("Next chapter (⌘→)")
                .imageScale(.medium)
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
    }

    private var extrasMenu: some View {
        Menu("More", systemImage: "ellipsis.circle") {
            Button("Previous Paragraph", systemImage: "arrow.up.to.line", action: player.previousParagraph)
                .keyboardShortcut(.leftArrow, modifiers: .option)
            Button("Next Paragraph", systemImage: "arrow.down.to.line", action: player.nextParagraph)
                .keyboardShortcut(.rightArrow, modifiers: .option)
            Divider()
            followNarrationToggle
            readingModePicker
            highlightPicker
            sleepTimerMenu
        }
        .menuIndicator(.hidden)
        .labelStyle(.iconOnly)
        .fixedSize()
    }

    private var followNarrationToggle: some View {
        @Bindable var settings = settings
        return Toggle("Follow Narration", isOn: $settings.followNarration)
    }

    private var readingModePicker: some View {
        @Bindable var settings = settings
        return Picker("Reading Mode", selection: $settings.readingMode) {
            ForEach(ReadingMode.allCases) { mode in
                Text(mode.label).tag(mode)
            }
        }
        .pickerStyle(.menu)
    }

    private var highlightPicker: some View {
        @Bindable var settings = settings
        return Picker("Highlight", selection: $settings.highlightMode) {
            ForEach(HighlightMode.allCases) { mode in
                Text(mode.label).tag(mode)
            }
        }
        .pickerStyle(.menu)
    }

    private var sleepTimerMenu: some View {
        Menu(player.sleepTimerActive == nil ? "Sleep Timer" : "Sleep Timer: On",
             systemImage: player.sleepTimerActive == nil ? "moon" : "moon.fill") {
            ForEach(SleepTimerOption.all) { option in
                Button(option.label) { player.setSleepTimer(option) }
            }
            if player.sleepTimerActive != nil {
                Divider()
                Button("Cancel Timer", action: player.cancelSleepTimer)
            }
        }
    }
}

struct SpeedMenu: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Menu {
            ForEach(AppSettings.speedPresets, id: \.self) { preset in
                Button {
                    settings.speechRate = preset
                } label: {
                    if abs(settings.speechRate - preset) < 0.01 {
                        Label(speedLabel(preset), systemImage: "checkmark")
                    } else {
                        Text(speedLabel(preset))
                    }
                }
            }
            Divider()
            Slider(value: $settings.speechRate, in: 0.5...4.0, step: 0.05) {
                Text("Speed")
            }
        } label: {
            Text(speedLabel(settings.speechRate))
                .monospacedDigit()
                .frame(minWidth: 44)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Playback speed")
        .accessibilityLabel("Playback speed \(speedLabel(settings.speechRate))")
    }

    private func speedLabel(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(rounded))×"
            : "\(rounded.formatted(.number.precision(.fractionLength(0...2))))×"
    }
}

struct VoiceMenu: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Menu("Voice", systemImage: "person.wave.2") {
            ForEach(groupedVoices, id: \.language) { group in
                Section(languageName(group.language)) {
                    ForEach(group.voices, id: \.identifier) { voice in
                        Button {
                            settings.voiceIdentifier = voice.identifier
                        } label: {
                            if voice.identifier == currentVoiceIdentifier {
                                Label(voiceLabel(voice), systemImage: "checkmark")
                            } else {
                                Text(voiceLabel(voice))
                            }
                        }
                    }
                }
            }
        }
        .menuIndicator(.hidden)
        .labelStyle(.iconOnly)
        .fixedSize()
        .help("Voice: \(currentVoiceName)")
        .accessibilityLabel("Voice, currently \(currentVoiceName)")
    }

    private var currentVoiceIdentifier: String {
        SpeechEngine.resolveVoice(identifier: settings.voiceIdentifier).voice?.identifier ?? ""
    }

    private var currentVoiceName: String {
        SpeechEngine.resolveVoice(identifier: settings.voiceIdentifier).voice?.name ?? "System Default"
    }

    private struct VoiceGroup {
        var language: String
        var voices: [AVSpeechSynthesisVoice]
    }

    private var groupedVoices: [VoiceGroup] {
        let voices = SpeechEngine.availableVoices()
        let grouped = Dictionary(grouping: voices) { $0.language }
        return grouped
            .map { VoiceGroup(language: $0.key, voices: $0.value) }
            .sorted {
                let preferred = Locale.current.language.languageCode?.identifier ?? "en"
                let aPreferred = $0.language.hasPrefix(preferred)
                let bPreferred = $1.language.hasPrefix(preferred)
                if aPreferred != bPreferred { return aPreferred }
                return $0.language < $1.language
            }
    }

    private func voiceLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        voice.quality == .enhanced || voice.quality == .premium
            ? "\(voice.name) (Enhanced)"
            : voice.name
    }

    private func languageName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }
}
