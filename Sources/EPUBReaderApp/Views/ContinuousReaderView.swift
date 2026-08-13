import AppKit
import EPUBCore
import SwiftUI

/// Vertically scrolling reading mode.
///
/// Auto-Advance uses real geometry, not appearance heuristics: each block
/// reports its frame in the scroll view's bounds space, and the pure
/// `ScrollFollowPolicy` decides whether the active block has left the
/// comfortable reading zone. Manual scrolling suspends following for a few
/// seconds; explicit playback/navigation actions resume it immediately.
struct ContinuousReaderView: View {
    let openBook: OpenBook
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Block frames in the scroll view's bounds coordinate space.
    @State private var blockFrames: [Int: CGRect] = [:]
    @State private var viewportSize: CGSize = .zero
    /// Most recent user-initiated scroll; auto-follow yields to it briefly so
    /// deliberate scrolling isn't fought by narration tracking.
    @State private var lastManualScroll = Date.distantPast
    @State private var scrollMonitor: Any?

    private static let scrollSpace = "readerScroll"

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
                        .background(
                            GeometryReader { blockProxy in
                                Color.clear.preference(
                                    key: BlockFramesKey.self,
                                    value: [blockIndex: blockProxy.frame(in: .named(Self.scrollSpace))]
                                )
                            }
                        )
                        .onDisappear {
                            blockFrames[blockIndex] = nil
                        }
                    }
                }
                .frame(maxWidth: settings.readerWidth)
                .padding(.horizontal, 48)
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: Self.scrollSpace)
            // Solid scroll-edge under the title bar: with the default soft
            // edge, large headings ghost through the window title.
            .modifier(HardTopScrollEdge())
            .onPreferenceChange(BlockFramesKey.self) { frames in
                blockFrames.merge(frames) { _, new in new }
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { size in
                viewportSize = size
            }
            .scrollIndicators(.automatic)
            .onChange(of: player.currentPosition) { _, newPosition in
                followPlayback(to: newPosition, proxy: proxy)
            }
            .onChange(of: player.scrollRequestID) {
                scrollToCursor(proxy: proxy, animated: true)
            }
            .onChange(of: player.state) { _, newState in
                // An explicit playback action (play/pause) ends a manual-scroll
                // suspension, per the documented Auto-Advance behavior.
                if newState == .playing {
                    lastManualScroll = .distantPast
                }
            }
            .onChange(of: chapterIndex) {
                blockFrames.removeAll()
                proxy.scrollTo(-1, anchor: .top)
            }
            .task {
                // Initial reveal: a single immediate scroll can no-op while
                // the lazy content is still materializing (restored positions
                // deep in a chapter land at the top instead). Retry briefly
                // until the cursor block reports a frame.
                for attempt in 0..<5 {
                    scrollToCursor(proxy: proxy, animated: false)
                    try? await Task.sleep(for: .milliseconds(attempt == 0 ? 150 : 350))
                    if let position = player.currentPosition,
                       position.chapterIndex == chapterIndex,
                       blockFrames[position.blockIndex] != nil {
                        break
                    }
                }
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

    // MARK: - Auto-Advance

    /// Scroll only when Auto-Advance is on, the active block has left the
    /// comfortable zone, and the user isn't mid-manual-scroll.
    private func followPlayback(to position: TextPosition?, proxy: ScrollViewProxy) {
        guard settings.autoAdvance,
              let position, position.chapterIndex == chapterIndex,
              Date.now.timeIntervalSince(lastManualScroll) > 3.0
        else { return }
        let viewport = CGRect(origin: .zero, size: viewportSize)
        guard viewportSize.height > 0 else { return }
        if ScrollFollowPolicy.shouldScroll(blockFrame: blockFrames[position.blockIndex], viewport: viewport) {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                proxy.scrollTo(position.blockIndex, anchor: UnitPoint(x: 0, y: 0.25))
            }
        }
    }

    /// Explicit jumps (TOC, search, bookmarks, Return to Playback) always
    /// scroll, regardless of Auto-Advance.
    private func scrollToCursor(proxy: ScrollViewProxy, animated: Bool) {
        guard let position = player.currentPosition, position.chapterIndex == chapterIndex else { return }
        lastManualScroll = .distantPast
        withAnimation(animated && !reduceMotion ? .easeInOut(duration: 0.3) : nil) {
            proxy.scrollTo(position.blockIndex, anchor: UnitPoint(x: 0, y: 0.25))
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

/// Opaque top scroll-edge on macOS 26+ (where the default soft edge lets
/// large headings ghost through the window title); no-op on macOS 15.
struct HardTopScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            content
        }
    }
}

/// Aggregates block frames (scroll-space coordinates) per layout pass.
private struct BlockFramesKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}
