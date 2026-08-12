import AVFoundation
import EPUBCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            PlaybackSettingsPane()
                .tabItem { Label("Playback", systemImage: "play.circle") }
            ReadingSettingsPane()
                .tabItem { Label("Reading", systemImage: "textformat.size") }
            SkippingSettingsPane()
                .tabItem { Label("Skipping", systemImage: "forward.frame") }
            PronunciationSettingsPane()
                .tabItem { Label("Pronunciation", systemImage: "waveform") }
            AboutSettingsPane()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 520, height: 420)
    }
}

struct PlaybackSettingsPane: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Picker("Default voice", selection: $settings.voiceIdentifier) {
                Text("System Default").tag(String?.none)
                ForEach(SpeechEngine.availableVoices(), id: \.identifier) { voice in
                    Text("\(voice.name) — \(Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language)")
                        .tag(String?.some(voice.identifier))
                }
            }
            LabeledContent("Speech speed") {
                VStack(alignment: .trailing) {
                    Slider(value: $settings.speechRate, in: 0.5...4.0, step: 0.05) {
                        Text("Speech speed")
                    }
                    Text("\(settings.speechRate.formatted(.number.precision(.fractionLength(0...2))))×")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Picker("Highlight while reading", selection: $settings.highlightMode) {
                ForEach(HighlightMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            Toggle("Continue automatically between chapters", isOn: $settings.autoContinueChapters)
            Toggle("Auto-Advance", isOn: $settings.autoAdvance)
                .help("Automatically scroll or turn pages to keep the sentence being read visible")
        }
        .formStyle(.grouped)
    }
}

struct ReadingSettingsPane: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Picker("Reading mode", selection: $settings.readingMode) {
                ForEach(ReadingMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            LabeledContent("Text size") {
                Slider(value: $settings.fontSize, in: 12...32, step: 1) {
                    Text("Text size")
                } minimumValueLabel: {
                    Text("A").font(.footnote)
                } maximumValueLabel: {
                    Text("A").font(.title3)
                }
            }
            LabeledContent("Reader width") {
                Slider(value: $settings.readerWidth, in: 440...900, step: 20) {
                    Text("Reader width")
                }
            }
            Picker("Appearance", selection: $settings.appearance) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Section {
                Picker("Progress calculation", selection: $settings.progressScope) {
                    Text("Entire Book").tag(ProgressScope.entireBook)
                    Text("Main Content Only").tag(ProgressScope.mainContentOnly)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Main Content Only excludes identifiable back matter (notes, references, bibliography, index, appendices) and decorative front matter from the percentage. Your reading position never changes — only how it's measured.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct SkippingSettingsPane: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle("Skip footnotes", isOn: $settings.skipSettings.skipFootnotes)
                Toggle("Skip endnotes", isOn: $settings.skipSettings.skipEndnotes)
                Toggle("Skip citations", isOn: $settings.skipSettings.skipCitations)
                Toggle("Skip tables", isOn: $settings.skipSettings.skipTables)
                Toggle("Skip image captions", isOn: $settings.skipSettings.skipImageCaptions)
                Toggle("Skip reference sections", isOn: $settings.skipSettings.skipReferences)
            } footer: {
                Text("Skipped content stays visible in the reader — it just isn't spoken. Citation detection is conservative: ordinary parenthetical prose is always read.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct PronunciationSettingsPane: View {
    @Environment(AppModel.self) private var appModel
    @Environment(AppSettings.self) private var settings
    @State private var newWritten = ""
    @State private var newSpoken = ""

    var body: some View {
        VStack(spacing: 0) {
            if appModel.globalPronunciations.isEmpty {
                ContentUnavailableView {
                    Label("No Pronunciation Rules", systemImage: "waveform")
                } description: {
                    Text("Rules replace how words are spoken, never how they look.")
                }
            } else {
                List {
                    ForEach(appModel.globalPronunciations) { rule in
                        HStack {
                            Text(rule.written).bold()
                            Image(systemName: "arrow.right")
                                .foregroundStyle(.tertiary)
                                .accessibilityLabel("is spoken as")
                            Text(rule.spoken)
                            Spacer()
                            Button("Test", systemImage: "speaker.wave.2") {
                                SpeechPreview.speak(rule.spoken, voiceIdentifier: settings.voiceIdentifier, rate: settings.speechRate)
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                        }
                    }
                    .onDelete { appModel.removeGlobalPronunciations(at: $0) }
                }
                .listStyle(.inset)
            }
            Divider()
            HStack {
                TextField("Written", text: $newWritten)
                TextField("Speak as", text: $newSpoken)
                Button("Add", action: add)
                    .disabled(newWritten.trimmingCharacters(in: .whitespaces).isEmpty
                              || newSpoken.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(12)
        }
    }

    private func add() {
        appModel.addGlobalPronunciation(PronunciationRule(
            written: newWritten.trimmingCharacters(in: .whitespaces),
            spoken: newSpoken.trimmingCharacters(in: .whitespaces)
        ))
        newWritten = ""
        newSpoken = ""
    }
}

struct AboutSettingsPane: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "book.closed.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("EPUB Reader")
                .font(.title2)
                .bold()
            Text("Version 1.0")
                .foregroundStyle(.secondary)
            Divider()
                .frame(width: 240)
            VStack(spacing: 6) {
                Label("Everything stays on your Mac", systemImage: "lock")
                Text("Books, reading positions, bookmarks, and pronunciation rules are stored locally. Speech is synthesized on-device. Nothing is uploaded, and no analytics are collected. The app works fully offline.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            Spacer().frame(height: 4)
            Text("Open source under the MIT License.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
