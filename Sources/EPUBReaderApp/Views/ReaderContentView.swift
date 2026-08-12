import EPUBCore
import SwiftUI

/// Hosts the active reading mode and shared sentence-tap handling.
/// Both modes render the same blocks and derive everything from the player's
/// authoritative cursor, so switching modes preserves the reading position.
struct ReaderContentView: View {
    let openBook: OpenBook
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player
    @Environment(UIState.self) private var uiState

    var body: some View {
        Group {
            switch settings.readingMode {
            case .continuous:
                ContinuousReaderView(openBook: openBook)
            case .paged:
                PagedReaderView(openBook: openBook)
            }
        }
        .environment(\.openURL, OpenURLAction(handler: handleSentenceTap))
        // Explicit navigation (transport, TOC, search, bookmarks) and chapter
        // changes invalidate any pending selection rather than leaving a
        // stale confirmation target around.
        .onChange(of: player.scrollRequestID) {
            uiState.clearPendingSelection()
        }
        .onChange(of: player.displayedChapterIndex(in: openBook)) {
            uiState.clearPendingSelection()
        }
    }

    /// Sentence clicks arrive as epubpos://chapter/block/sentence links.
    /// Two-click confirmation: the first click only marks the sentence as
    /// pending; a second click on the same sentence within the timeout moves
    /// the cursor there and begins reading (deliberate double intent = read,
    /// regardless of prior play/pause state — documented behavior).
    private func handleSentenceTap(_ url: URL) -> OpenURLAction.Result {
        guard url.scheme == "epubpos" else { return .systemAction }
        let parts = [url.host().flatMap { Int($0) }] + url.pathComponents.dropFirst().map { Int($0) }
        guard parts.count == 3, let chapter = parts[0], let block = parts[1], let sentence = parts[2] else {
            return .handled
        }
        let position = TextPosition(chapterIndex: chapter, blockIndex: block, sentenceIndex: sentence)
        let outcome = ClickToReadGate.handleClick(
            on: position,
            pending: uiState.pendingSelection,
            pendingAge: uiState.pendingSelectionAge
        )
        if outcome.confirmed {
            uiState.clearPendingSelection()
            player.playFrom(position)
        } else {
            uiState.setPendingSelection(outcome.pending)
        }
        return .handled
    }
}

extension PlayerModel {
    /// The chapter the reader should display, clamped to the book.
    func displayedChapterIndex(in book: OpenBook) -> Int {
        min(max(currentPosition?.chapterIndex ?? 0, 0), book.parsed.chapters.count - 1)
    }
}
