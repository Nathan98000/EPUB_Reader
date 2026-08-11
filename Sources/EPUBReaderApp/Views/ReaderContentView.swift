import EPUBCore
import SwiftUI

/// The scrolling text of the current chapter, kept in sync with playback.
struct ReaderContentView: View {
    let openBook: OpenBook
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player

    @State private var visibleBlocks: Set<Int> = []

    private var chapterIndex: Int {
        min(player.currentPosition?.chapterIndex ?? 0, openBook.parsed.chapters.count - 1)
    }

    var body: some View {
        let chapter = openBook.parsed.chapters[max(chapterIndex, 0)]
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: settings.fontSize * 0.85) {
                    // Chapter title header, unless the content opens with its own
                    // identical heading (the common case).
                    if !chapterHasOwnTitleHeading(chapter) {
                        Text(chapter.title)
                            .font(.system(size: settings.fontSize * 1.7, weight: .bold, design: .serif))
                            .padding(.bottom, settings.fontSize)
                    }
                    Color.clear.frame(height: 1).id(-1)
                    ForEach(Array(chapter.blocks.enumerated()), id: \.offset) { blockIndex, block in
                        BlockView(
                            block: block,
                            blockIndex: blockIndex,
                            chapterIndex: chapter.index,
                            resourceRoot: openBook.parsed.resourceRoot
                        )
                        .id(blockIndex)
                        .onAppear { visibleBlocks.insert(blockIndex) }
                        .onDisappear { visibleBlocks.remove(blockIndex) }
                    }
                }
                .frame(maxWidth: settings.readerWidth)
                .padding(.horizontal, 48)
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .onChange(of: player.currentPosition) { _, newPosition in
                followPlayback(to: newPosition, proxy: proxy)
            }
            .onChange(of: player.scrollRequestID) {
                scrollToCurrent(proxy: proxy, force: true)
            }
            .onChange(of: chapterIndex) {
                visibleBlocks.removeAll()
                proxy.scrollTo(-1, anchor: .top)
            }
            .task {
                scrollToCurrent(proxy: proxy, force: true)
            }
        }
        .environment(\.openURL, OpenURLAction(handler: handleSentenceTap))
    }

    private func chapterHasOwnTitleHeading(_ chapter: Chapter) -> Bool {
        chapter.blocks.contains { block in
            if case .heading = block.kind {
                return block.text.trimmingCharacters(in: .whitespaces) == chapter.title
            }
            return false
        }
    }

    /// Scroll only when the active block isn't comfortably visible.
    private func followPlayback(to position: TextPosition?, proxy: ScrollViewProxy) {
        guard let position, position.chapterIndex == chapterIndex else { return }
        if !visibleBlocks.contains(position.blockIndex) {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(position.blockIndex, anchor: .center)
            }
        }
    }

    private func scrollToCurrent(proxy: ScrollViewProxy, force: Bool) {
        guard let position = player.currentPosition, position.chapterIndex == chapterIndex else { return }
        withAnimation(force ? nil : .easeInOut(duration: 0.3)) {
            proxy.scrollTo(position.blockIndex, anchor: .center)
        }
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
