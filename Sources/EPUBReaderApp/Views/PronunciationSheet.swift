import AVFoundation
import EPUBCore
import SwiftUI

/// Quick entry for a pronunciation rule, scoped globally or to the open book.
struct PronunciationSheet: View {
    let openBook: OpenBook
    @Environment(AppModel.self) private var appModel
    @Environment(AppSettings.self) private var settings
    @Environment(UIState.self) private var uiState
    @Environment(\.dismiss) private var dismiss

    @State private var written = ""
    @State private var spoken = ""
    @State private var scope: Scope = .global

    enum Scope: String, CaseIterable, Identifiable {
        case global, thisBook
        var id: String { rawValue }
        var label: String {
            switch self {
            case .global: "All books"
            case .thisBook: "This book only"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Pronunciation")
                .font(.title3)
                .bold()
            Text("When the written text appears, the voice will say the replacement instead. The book's visible text never changes.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Form {
                TextField("Written text", text: $written, prompt: Text("Csikszentmihalyi"))
                TextField("Speak as", text: $spoken, prompt: Text("cheeks-sent-me-high"))
                Picker("Applies to", selection: $scope) {
                    ForEach(Scope.allCases) { scope in
                        Text(scope.label).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
            }
            .formStyle(.columns)

            HStack {
                Button("Paste Word from Clipboard", systemImage: "doc.on.clipboard", action: pasteFromClipboard)
                    .font(.callout)
                Spacer()
                Button("Test", systemImage: "speaker.wave.2", action: test)
                    .disabled(spoken.isEmpty)
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(written.trimmingCharacters(in: .whitespaces).isEmpty
                              || spoken.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 440)
        .onAppear { uiState.textEntryActive = true }
        .onDisappear { uiState.textEntryActive = false }
    }

    private func pasteFromClipboard() {
        if let text = NSPasteboard.general.string(forType: .string) {
            written = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func test() {
        SpeechPreview.speak(spoken, voiceIdentifier: settings.voiceIdentifier, rate: settings.speechRate)
    }

    private func add() {
        let rule = PronunciationRule(
            written: written.trimmingCharacters(in: .whitespaces),
            spoken: spoken.trimmingCharacters(in: .whitespaces)
        )
        switch scope {
        case .global:
            appModel.addGlobalPronunciation(rule)
        case .thisBook:
            appModel.addBookPronunciation(rule, bookID: openBook.record.id)
        }
        dismiss()
    }
}

/// A tiny standalone synthesizer for previewing pronunciations without
/// touching the main playback engine.
enum SpeechPreview {
    private static let synthesizer = AVSpeechSynthesizer()

    static func speak(_ text: String, voiceIdentifier: String?, rate: Double) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = SpeechEngine.resolveVoice(identifier: voiceIdentifier).voice
        utterance.rate = SpeechEngine.engineRate(forMultiplier: rate)
        synthesizer.speak(utterance)
    }
}
