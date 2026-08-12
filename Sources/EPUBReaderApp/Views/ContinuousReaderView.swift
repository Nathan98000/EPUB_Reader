import AppKit
import EPUBCore
import SwiftUI

/// Vertically scrolling reading mode, kept in sync with playback.
struct ContinuousReaderView: View {
    let openBook: OpenBook
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player

    @State private var visibleBlocks: Set<Int> = []
    /// Most recent user-initiated scroll; auto-follow yields to it briefly so
    /// deliberate scrolling isn't fought by narration tracking.
    @State private var lastManualScroll = Date.distantPast
    @State private var scrollMonitor: Any?

    private var chapterIndex: Int {
        player.displayedChapterIndex(in: openBook)
    }

    var body: some View {
        let chapter = openBook.parsed.chapters[chapterIndex]
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: settings.fontSize * 0.85) {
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
                scrollToCursor(proxy: proxy, animated: true)
            }
            .onChange(of: chapterIndex) {
                visibleBlocks.removeAll()
                proxy.scrollTo(-1, anchor: .top)
            }
            .task {
                scrollToCursor(proxy: proxy, animated: false)
            }
        }
        .onAppear(perform: installScrollMonitor)
        .onDisappear(perform: removeScrollMonitor)
    }

    private func chapterHasOwnTitleHeading(_ chapter: Chapter) -> Bool {
        chapter.blocks.contains { block in
            if case .heading = block.kind {
                return block.text.trimmingCharacters(in: .whitespaces) == chapter.title
            }
            return false
        }
    }

    // MARK: - Narration following

    /// Follow the cursor only when enabled, the block is off-screen, and the
    /// user hasn't just scrolled somewhere on purpose.
    private func followPlayback(to position: TextPosition?, proxy: ScrollViewProxy) {
        guard settings.followNarration,
              let position, position.chapterIndex == chapterIndex,
              !visibleBlocks.contains(position.blockIndex),
              Date.now.timeIntervalSince(lastManualScroll) > 3.0
        else { return }
        withAnimation(.easeInOut(duration: 0.3)) {
            proxy.scrollTo(position.blockIndex, anchor: .center)
        }
    }

    /// Explicit jumps (TOC, search, bookmarks, Return to Playback) always scroll.
    private func scrollToCursor(proxy: ScrollViewProxy, animated: Bool) {
        guard let position = player.currentPosition, position.chapterIndex == chapterIndex else { return }
        lastManualScroll = .distantPast
        withAnimation(animated ? .easeInOut(duration: 0.3) : nil) {
            proxy.scrollTo(position.blockIndex, anchor: .center)
        }
    }

    // MARK: - Manual-scroll detection

    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            lastManualScroll = .now
            return event
        }
    }

    private func removeScrollMonitor() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
        }
        scrollMonitor = nil
    }
}
