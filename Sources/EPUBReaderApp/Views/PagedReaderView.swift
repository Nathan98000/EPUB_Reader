import EPUBCore
import SwiftUI

/// Paged reading mode with genuine pagination: block heights are measured at
/// the actual reader width, blocks are partitioned into viewport-sized pages,
/// and each page renders only its own blocks. Page turns use a push
/// transition. The page shown is derived from the same semantic cursor as the
/// continuous mode, so switching modes preserves the position.
struct PagedReaderView: View {
    let openBook: OpenBook
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player

    @State private var layout = PageLayout()
    @State private var measuredHeights: [Int: Double] = [:]
    @State private var pageIndex = 0
    @State private var turnDirection: Edge = .trailing

    private var chapterIndex: Int {
        player.displayedChapterIndex(in: openBook)
    }

    var body: some View {
        let chapter = openBook.parsed.chapters[chapterIndex]
        GeometryReader { geometry in
            let contentWidth = min(settings.readerWidth, max(geometry.size.width - 96, 300))
            let pageHeight = max(geometry.size.height - 72, 200)

            ZStack {
                // Render only a layout computed for the chapter on screen.
                if layout.chapterIndex == chapter.index, layout.pages.indices.contains(pageIndex) {
                    PageColumn(
                        chapter: chapter,
                        blockIndices: layout.pages[pageIndex],
                        resourceRoot: openBook.parsed.resourceRoot,
                        blockSpacing: blockSpacing
                    )
                    .frame(width: contentWidth, height: pageHeight, alignment: .top)
                    .clipped()
                    .id("\(chapterIndex)-\(pageIndex)")
                    .transition(.push(from: turnDirection))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                // Invisible measuring pass: renders every block at the actual
                // content width and records its height (highlight changes only
                // repaint backgrounds, so measured heights stay valid). Kept
                // zero-height so it never affects layout; opacity(0) rather
                // than hidden() because hidden views skip geometry callbacks.
                MeasuringColumn(
                    chapter: chapter,
                    resourceRoot: openBook.parsed.resourceRoot,
                    contentWidth: contentWidth,
                    blockSpacing: blockSpacing
                ) { heights in
                    // Preference callbacks arrive mid-layout, where state
                    // writes are discarded; defer to the next runloop tick.
                    Task { @MainActor in
                        measuredHeights = heights
                        relayout(chapter: chapter, heights: heights, pageHeight: pageHeight)
                    }
                }
                .frame(width: contentWidth, height: 0, alignment: .top)
                .clipped()
                .opacity(0)
                .allowsHitTesting(false)
            }
            .overlay(alignment: .leading) {
                PageTurnButton(direction: .previous, action: previousPage)
                    .disabled(!canGoBack)
            }
            .overlay(alignment: .trailing) {
                PageTurnButton(direction: .next, action: nextPage)
                    .disabled(!canGoForward)
            }
            .overlay(alignment: .bottom) {
                if layout.pages.count > 1 {
                    Text("\(pageIndex + 1) of \(layout.pages.count)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .padding(.bottom, 4)
                        .accessibilityLabel("Page \(pageIndex + 1) of \(layout.pages.count)")
                }
            }
            .onChange(of: geometry.size) {
                relayout(chapter: chapter, heights: measuredHeights, pageHeight: pageHeight)
            }
        }
        .onChange(of: player.currentPosition) { _, newPosition in
            followPlayback(to: newPosition)
        }
        .onChange(of: player.scrollRequestID) {
            showCursorPage(animated: true)
        }
        .onChange(of: chapterIndex) {
            layout = PageLayout()
            measuredHeights = [:]
            pageIndex = 0
        }
    }

    private var blockSpacing: Double { settings.fontSize * 0.85 }

    private var canGoBack: Bool {
        pageIndex > 0 || chapterIndex > 0
    }

    private var canGoForward: Bool {
        pageIndex + 1 < layout.pages.count || chapterIndex + 1 < openBook.parsed.chapters.count
    }

    // MARK: - Pagination

    private func relayout(chapter: Chapter, heights: [Int: Double], pageHeight: Double) {
        if CommandLine.arguments.contains("--debug-paged") {
            FileHandle.standardError.write(Data("[paged] relayout chapter=\(chapter.index) heights=\(heights.count)/\(chapter.blocks.count) pageHeight=\(pageHeight)\n".utf8))
        }
        // Measurement completes asynchronously; by the time it lands, the
        // displayed chapter may have changed (e.g. the restored reading
        // position arriving right after launch). Never install a layout for a
        // chapter that is no longer on screen — rendering chapter B with
        // chapter A's page indices was the launch-crash regression.
        guard chapter.index == chapterIndex else { return }
        let pages = ChapterPaginator.paginate(
            blockHeights: heights,
            blockCount: chapter.blocks.count,
            pageHeight: pageHeight,
            spacing: blockSpacing
        )
        guard !pages.isEmpty else { return }
        layout = PageLayout(
            chapterIndex: chapter.index,
            pages: pages,
            pageOfBlock: ChapterPaginator.pageMap(of: pages)
        )
        if !layout.pages.indices.contains(pageIndex) {
            pageIndex = max(layout.pages.count - 1, 0)
        }
        // Keep showing the cursor's page after a relayout.
        showCursorPage(animated: false)
    }

    // MARK: - Page turning

    private func nextPage() {
        if pageIndex + 1 < layout.pages.count {
            turn(to: pageIndex + 1)
        } else if chapterIndex + 1 < openBook.parsed.chapters.count {
            // Crossing a chapter moves the cursor (both modes stay in sync).
            player.jumpToChapter(chapterIndex + 1)
        }
    }

    private func previousPage() {
        if pageIndex > 0 {
            turn(to: pageIndex - 1)
        } else if chapterIndex > 0 {
            player.jumpToChapter(chapterIndex - 1)
        }
    }

    private func turn(to newIndex: Int) {
        turnDirection = newIndex > pageIndex ? .trailing : .leading
        withAnimation(.easeInOut(duration: 0.28)) {
            pageIndex = newIndex
        }
    }

    /// Advance pages automatically as narration moves, when Follow is on.
    private func followPlayback(to position: TextPosition?) {
        guard settings.followNarration,
              let position, position.chapterIndex == chapterIndex,
              layout.chapterIndex == chapterIndex,
              let target = layout.pageOfBlock[position.blockIndex],
              target != pageIndex
        else { return }
        turn(to: target)
    }

    /// Explicit jumps always reveal the cursor's page.
    private func showCursorPage(animated: Bool) {
        guard let position = player.currentPosition,
              position.chapterIndex == chapterIndex,
              layout.chapterIndex == chapterIndex,
              let target = layout.pageOfBlock[position.blockIndex],
              target != pageIndex
        else { return }
        if animated {
            turn(to: target)
        } else {
            pageIndex = target
        }
    }
}

/// Result of a pagination pass. `chapterIndex` records which chapter the
/// page indices were computed for; consumers must not apply it to any other.
private struct PageLayout {
    var chapterIndex: Int = -1
    var pages: [[Int]] = []
    var pageOfBlock: [Int: Int] = [:]
}

/// Renders one page's blocks (top-aligned column).
private struct PageColumn: View {
    let chapter: Chapter
    let blockIndices: [Int]
    let resourceRoot: URL
    let blockSpacing: Double

    var body: some View {
        VStack(alignment: .leading, spacing: blockSpacing) {
            // Defensive filter: a stale index must never trap, even if a new
            // layout/chapter mismatch is ever reintroduced upstream.
            ForEach(blockIndices.filter { chapter.blocks.indices.contains($0) }, id: \.self) { blockIndex in
                BlockView(
                    block: chapter.blocks[blockIndex],
                    blockIndex: blockIndex,
                    chapterIndex: chapter.index,
                    resourceRoot: resourceRoot
                )
            }
            Spacer(minLength: 0)
        }
    }
}

/// Off-screen measurement of every block's height at the real content width.
private struct MeasuringColumn: View {
    let chapter: Chapter
    let resourceRoot: URL
    let contentWidth: Double
    let blockSpacing: Double
    let onMeasured: ([Int: Double]) -> Void

    @State private var heights: [Int: Double] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: blockSpacing) {
            ForEach(Array(chapter.blocks.enumerated()), id: \.offset) { blockIndex, block in
                BlockView(
                    block: block,
                    blockIndex: blockIndex,
                    chapterIndex: chapter.index,
                    resourceRoot: resourceRoot
                )
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: BlockHeightsKey.self,
                            value: [blockIndex: proxy.size.height]
                        )
                    }
                )
            }
        }
        .frame(width: contentWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onPreferenceChange(BlockHeightsKey.self) { heights in
            if CommandLine.arguments.contains("--debug-paged") {
                FileHandle.standardError.write(Data("[paged] measured \(heights.count)/\(chapter.blocks.count) blocks\n".utf8))
            }
            if heights.count >= chapter.blocks.count {
                onMeasured(heights)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Hover-revealed page chevron.
private struct PageTurnButton: View {
    enum Direction {
        case previous, next
    }

    let direction: Direction
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(
            direction == .next ? "Next Page" : "Previous Page",
            systemImage: direction == .next ? "chevron.right" : "chevron.left",
            action: action
        )
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.title2)
        .frame(width: 44, height: 44)
        .background(.regularMaterial, in: .circle)
        .opacity(hovering ? 1.0 : 0.35)
        .padding(.horizontal, 10)
        .onHover { hovering = $0 }
        .help(direction == .next ? "Next page" : "Previous page")
    }
}

/// Aggregates per-block measured heights in a single layout pass.
private struct BlockHeightsKey: PreferenceKey {
    static let defaultValue: [Int: Double] = [:]
    static func reduce(value: inout [Int: Double], nextValue: () -> [Int: Double]) {
        value.merge(nextValue()) { _, new in new }
    }
}
