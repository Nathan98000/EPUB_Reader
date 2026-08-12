import AppKit
import SwiftUI

@main
struct EPUBReaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appModel = AppModel()
    @State private var settings = AppSettings()
    @State private var player = PlayerModel()
    @State private var uiState = UIState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appModel)
                .environment(settings)
                .environment(player)
                .environment(uiState)
                .preferredColorScheme(settings.appearance.colorScheme)
                .frame(minWidth: 760, minHeight: 520)
        }
        .commands {
            PlaybackCommands()
        }

        Settings {
            SettingsView()
                .environment(appModel)
                .environment(settings)
                .environment(player)
                .preferredColorScheme(settings.appearance.colorScheme)
        }
    }
}

extension AppearanceMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Transient UI flags shared between views and menu commands.
@Observable
final class UIState {
    var showingSearch = false
    var showingBookmarks = false
    var showingPronunciationSheet = false
    /// True while any text-entry surface is up, so plain-key menu shortcuts
    /// (Space, arrows) don't steal keystrokes from text fields.
    var textEntryActive = false
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched via `swift run` (no bundle): become a real app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

/// Published by the reader scene while a book is open, so menu commands can
/// re-evaluate reliably. Plain model references captured in a `Commands`
/// struct are built once and never invalidated — the original cause of
/// permanently disabled keyboard shortcuts. FocusedValues are the supported
/// invalidation path.
struct ReaderCommandContext {
    let player: PlayerModel
    let uiState: UIState
    /// False while a text-entry surface is up, so plain-key shortcuts
    /// (Space, arrows) don't steal keystrokes from text fields.
    let plainKeysActive: Bool
    let isPlaying: Bool
}

extension FocusedValues {
    @Entry var readerCommands: ReaderCommandContext?
}

/// Menu commands provide the documented keyboard shortcuts.
struct PlaybackCommands: Commands {
    @FocusedValue(\.readerCommands) private var context

    var body: some Commands {
        CommandMenu("Playback") {
            Button((context?.isPlaying ?? false) ? "Pause" : "Play") {
                context?.player.togglePlayPause()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(!plainKeysActive)

            Divider()

            Button("Previous Sentence") { context?.player.previousSentence() }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!plainKeysActive)
            Button("Next Sentence") { context?.player.nextSentence() }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!plainKeysActive)
            Button("Previous Paragraph") { context?.player.previousParagraph() }
                .keyboardShortcut(.leftArrow, modifiers: .option)
                .disabled(context == nil)
            Button("Next Paragraph") { context?.player.nextParagraph() }
                .keyboardShortcut(.rightArrow, modifiers: .option)
                .disabled(context == nil)
            Button("Previous Chapter") { context?.player.previousChapter() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(context == nil)
            Button("Next Chapter") { context?.player.nextChapter() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(context == nil)

            Divider()

            Button("Find in Book…") { context?.uiState.showingSearch = true }
                .keyboardShortcut("f")
                .disabled(context == nil)
        }
    }

    private var plainKeysActive: Bool {
        context?.plainKeysActive ?? false
    }
}
