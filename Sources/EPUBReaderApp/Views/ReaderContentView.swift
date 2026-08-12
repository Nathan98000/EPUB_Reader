import EPUBCore
import SwiftUI

/// Hosts the active reading mode and shared sentence-tap handling.
/// Both modes render the same blocks and derive everything from the player's
/// authoritative cursor, so switching modes preserves the reading position.
struct ReaderContentView: View {
    let openBook: OpenBook
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player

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
    }

    /// Sentence taps arrive as epubpos://chapter/block/sentence links.
    private func handleSentenceTap(_ url: URL) -> OpenURLAction.Result {
        guard url.scheme == "epubpos" else { return .systemAction }
        let parts = [url.host().flatMap { Int($0) }] + url.pathComponents.dropFirst().map { Int($0) }
        guard parts.count == 3, let chapter = parts[0], let block = parts[1], let sentence = parts[2] else {
            return .handled
        }
        player.jump(to: TextPosition(chapterIndex: chapter, blockIndex: block, sentenceIndex: sentence))
        return .handled
    }
}

extension PlayerModel {
    /// The chapter the reader should display, clamped to the book.
    func displayedChapterIndex(in book: OpenBook) -> Int {
        min(max(currentPosition?.chapterIndex ?? 0, 0), book.parsed.chapters.count - 1)
    }
}
