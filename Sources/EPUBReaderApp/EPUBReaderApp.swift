import AppKit
import EPUBCore
import SwiftUI

@main
struct EPUBReaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appModel = AppModel()
    @State private var settings = AppSettings()
    @State private var player = PlayerModel()
    @State private var uiState = UIState()

    var body: some Scene {
        // A single-window application: `Window` (unlike `WindowGroup`) creates
        // exactly one window — no New Window command, no window duplication,
        // and every book opens by navigating within this window.
        Window("EPUB Reader", id: "main") {
            RootView(fileOpenInbox: appDelegate.fileOpenInbox)
                .environment(appModel)
                .environment(settings)
                .environment(player)
                .environment(uiState)
                .preferredColorScheme(settings.appearance.colorScheme)
                .frame(minWidth: 760, minHeight: 520)
        }
        .windowToolbarStyle(.unified)
        .commands {
            // Remove File > New (⌘N would otherwise be inherited).
            CommandGroup(replacing: .newItem) {}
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

    /// `preferredColorScheme` does not reliably retint a `Window` scene's
    /// chrome on macOS; setting the application appearance does, and also
    /// covers the Settings window.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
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

    /// The sentence awaiting read-from-here confirmation (first click of the
    /// two-click interaction). Ephemeral: never persisted, never affects
    /// playback, expires automatically.
    private(set) var pendingSelection: TextPosition?
    private(set) var pendingSelectionDate = Date.distantPast
    private var expiryTask: Task<Void, Never>?

    var pendingSelectionAge: TimeInterval {
        Date.now.timeIntervalSince(pendingSelectionDate)
    }

    func setPendingSelection(_ position: TextPosition?) {
        pendingSelection = position
        pendingSelectionDate = position == nil ? .distantPast : .now
        expiryTask?.cancel()
        expiryTask = nil
        guard position != nil else { return }
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ClickToReadGate.defaultTimeout))
            guard !Task.isCancelled else { return }
            self?.pendingSelection = nil
        }
    }

    func clearPendingSelection() {
        setPendingSelection(nil)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let fileOpenInbox = FileOpenInbox()

    /// Finder "Open With", double-click, and Dock drops. SwiftUI's
    /// `onOpenURL` reports only the first file when several are opened.
    func application(_ application: NSApplication, open urls: [URL]) {
        fileOpenInbox.receive(urls.filter(\.isFileURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched via `swift run` (no bundle): become a real app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        // Single-window app: no macOS window tabbing (removes the View > Tab
        // commands and the tab bar entirely).
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    /// Closing the only window quits; activating from the Dock therefore
    /// always relaunches into exactly one primary window.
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
    let settings: AppSettings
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

            Button("Increase Speed") { context?.settings.increaseSpeed() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .disabled(context == nil)
            Button("Decrease Speed") { context?.settings.decreaseSpeed() }
                .keyboardShortcut(",", modifiers: [.command, .shift])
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
