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
            PlaybackCommands(appModel: appModel, player: player, uiState: uiState)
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

/// Menu commands provide the documented keyboard shortcuts.
struct PlaybackCommands: Commands {
    let appModel: AppModel
    let player: PlayerModel
    let uiState: UIState

    private var shortcutsActive: Bool {
        appModel.openBook != nil && !uiState.textEntryActive
            && !uiState.showingSearch && !uiState.showingPronunciationSheet
    }

    var body: some Commands {
        CommandMenu("Playback") {
            Button(player.isPlaying ? "Pause" : "Play", action: player.togglePlayPause)
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!shortcutsActive)

            Divider()

            Button("Previous Sentence", action: player.previousSentence)
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!shortcutsActive)
            Button("Next Sentence", action: player.nextSentence)
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!shortcutsActive)
            Button("Previous Paragraph", action: player.previousParagraph)
                .keyboardShortcut(.leftArrow, modifiers: .option)
                .disabled(!shortcutsActive)
            Button("Next Paragraph", action: player.nextParagraph)
                .keyboardShortcut(.rightArrow, modifiers: .option)
                .disabled(!shortcutsActive)
            Button("Previous Chapter", action: player.previousChapter)
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(!shortcutsActive)
            Button("Next Chapter", action: player.nextChapter)
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(!shortcutsActive)

            Divider()

            Button("Find in Book…") { uiState.showingSearch = true }
                .keyboardShortcut("f")
                .disabled(appModel.openBook == nil)
        }
    }
}
