import AppKit
import EPUBCore
import SwiftUI

/// Paged reading mode with sentence-granular pagination.
///
/// Whole-block heights come from an invisible measuring pass rendering the
/// real BlockViews; blocks taller than a page are split at sentence
/// boundaries (run heights measured with TextKit at the same width/font, with
/// a safety margin). The result is the invariant the reader relies on:
/// **every sentence has a deterministic page** (`ChapterPaginator.pageIndex`).
///
/// The displayed page is *derived* from the authoritative playback cursor
/// whenever Auto-Advance is on (`PageFollowPolicy`); manual page turns hold
/// the view briefly, and explicit navigation always re-syncs. With
/// Auto-Advance off, pages move only by hand while playback continues
/// underneath.
struct PagedReaderView: View {
    let openBook: OpenBook
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var layout = PageLayoutState()
    @State private var measuredHeights: [Int: Double] = [:]
    @State private var displayedPage = 0
    @State private var turnDirection: Edge = .trailing
    /// The first completed layout reveals the cursor's page regardless of
    /// Auto-Advance (opening a book at a saved position must show it).
    @State private var hasRevealedInitialPage = false
    /// Set by manual page turns; suspends Auto-Advance until it expires or
    /// an explicit playback/navigation action occurs.
    @State private var manualHoldUntil = Date.distantPast

    private var chapterIndex: Int {
        player.displayedChapterIndex(in: openBook)
    }

    var body: some View {
        let chapter = openBook.parsed.chapters[chapterIndex]
        GeometryReader { geometry in
            let contentWidth = min(settings.readerWidth, max(geometry.size.width - 96, 300))
            let pageHeight = max(geometry.size.height - 72, 200)

            ZStack {
                if layout.chapterIndex == chapter.index, layout.pages.indices.contains(displayedPage) {
                    PageColumn(
                        chapter: chapter,
                        slices: layout.pages[displayedPage],
                        resourceRoot: openBook.parsed.resourceRoot,
                        blockSpacing: blockSpacing
                    )
                    .frame(width: contentWidth, height: pageHeight, alignment: .top)
                    .clipped()
                    .id("\(chapterIndex)-\(displayedPage)")
                    .transition(.push(from: turnDirection))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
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
                        relayout(chapter: chapter, heights: heights, pageHeight: pageHeight, contentWidth: contentWidth)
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
                    Text("\(displayedPage + 1) of \(layout.pages.count)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .padding(.bottom, 4)
                        .accessibilityLabel("Page \(displayedPage + 1) of \(layout.pages.count)")
                }
            }
            .onChange(of: geometry.size) {
                relayout(chapter: chapter, heights: measuredHeights, pageHeight: pageHeight, contentWidth: contentWidth)
            }
            .onChange(of: settings.fontSize) {
                // Fonts change block heights; measurements will stream in and
                // trigger relayout, but drop the stale layout immediately.
                layout = PageLayoutState()
            }
            .modifier(HardTopScrollEdge())
        }
        .onChange(of: player.currentPosition) {
            reconcile(userInitiated: false)
        }
        .onChange(of: player.scrollRequestID) {
            manualHoldUntil = .distantPast
            reconcile(userInitiated: true)
        }
        .onChange(of: settings.autoAdvance) { _, enabled in
            if enabled {
                manualHoldUntil = .distantPast
                reconcile(userInitiated: false)
            }
        }
        .onChange(of: chapterIndex) {
            layout = PageLayoutState()
            measuredHeights = [:]
            displayedPage = 0
        }
    }

    private var blockSpacing: Double { settings.fontSize * 0.85 }

    private var canGoBack: Bool {
        displayedPage > 0 || chapterIndex > 0
    }

    private var canGoForward: Bool {
        displayedPage + 1 < layout.pages.count || chapterIndex + 1 < openBook.parsed.chapters.count
    }

    /// The page containing the authoritative cursor, in the current layout.
    private var cursorPage: Int? {
        guard let position = player.currentPosition,
              position.chapterIndex == chapterIndex,
              layout.chapterIndex == chapterIndex
        else { return nil }
        return ChapterPaginator.pageIndex(of: position, in: layout.pages)
    }

    // MARK: - Pagination

    private func relayout(chapter: Chapter, heights: [Int: Double], pageHeight: Double, contentWidth: Double) {
        if CommandLine.arguments.contains("--debug-paged") {
            let missing = chapter.blocks.indices.filter { heights[$0] == nil }
            FileHandle.standardError.write(Data("[paged] relayout chapter=\(chapter.index) (displayed \(chapterIndex)) heights=\(heights.count)/\(chapter.blocks.count) missing=\(missing.prefix(8)) pageHeight=\(pageHeight)\n".utf8))
        }
        guard chapter.index == chapterIndex, pageHeight > 0 else { return }
        guard chapter.blocks.indices.allSatisfy({ heights[$0] != nil }) else { return }

        let blocks = chapter.blocks.indices.map {
            ChapterPaginator.BlockLayout(
                height: heights[$0] ?? 0,
                sentenceCount: chapter.blocks[$0].sentences.count
            )
        }
        let measurer = SentenceRunMeasurer(
            chapter: chapter,
            contentWidth: contentWidth,
            fontSize: settings.fontSize
        )
        let pages = ChapterPaginator.paginate(
            blocks: blocks,
            pageHeight: pageHeight,
            spacing: blockSpacing
        ) { blockIndex, sentences in
            measurer.height(blockIndex: blockIndex, sentences: sentences)
        }
        guard !pages.isEmpty else { return }
        if !hasRevealedInitialPage {
            // Set the page BEFORE the layout becomes renderable, so the very
            // first painted page is the cursor's page (no page-1 flash when
            // opening at a saved position).
            hasRevealedInitialPage = true
            if let position = player.currentPosition,
               position.chapterIndex == chapter.index,
               let target = ChapterPaginator.pageIndex(of: position, in: pages) {
                displayedPage = target
            } else {
                displayedPage = 0
            }
            layout = PageLayoutState(chapterIndex: chapter.index, pages: pages)
            return
        }
        layout = PageLayoutState(chapterIndex: chapter.index, pages: pages)
        // A fresh layout must immediately re-resolve the cursor's page:
        // asynchronous pagination may finish after playback has advanced.
        reconcile(userInitiated: false, clampOnly: !settings.autoAdvance)
    }

    // MARK: - Page display reconciliation (single decision point)

    /// Reconciles the displayed page with the cursor page via the pure
    /// follow policy. `userInitiated` (explicit jumps) always reveals the
    /// cursor page, regardless of Auto-Advance.
    private func reconcile(userInitiated: Bool, clampOnly: Bool = false) {
        guard layout.chapterIndex == chapterIndex, !layout.pages.isEmpty else { return }
        let target: Int
        if userInitiated, let cursorPage {
            target = cursorPage
        } else if clampOnly {
            target = min(max(displayedPage, 0), layout.pages.count - 1)
        } else {
            target = PageFollowPolicy.displayedPage(
                cursorPage: cursorPage,
                currentPage: displayedPage,
                pageCount: layout.pages.count,
                autoAdvance: settings.autoAdvance,
                manualHold: Date.now < manualHoldUntil
            )
        }
        if target != displayedPage {
            turn(to: target)
        }
    }

    // MARK: - Manual page turning

    private func nextPage() {
        manualHoldUntil = Date(timeIntervalSinceNow: 8)
        if displayedPage + 1 < layout.pages.count {
            turn(to: displayedPage + 1)
        } else if chapterIndex + 1 < openBook.parsed.chapters.count {
            player.jumpToChapter(chapterIndex + 1)
        }
    }

    private func previousPage() {
        manualHoldUntil = Date(timeIntervalSinceNow: 8)
        if displayedPage > 0 {
            turn(to: displayedPage - 1)
        } else if chapterIndex > 0 {
            player.jumpToChapter(chapterIndex - 1)
        }
    }

    /// The page state updates immediately; only the visual transition
    /// animates, so narration is never delayed by the animation. Respects
    /// Reduce Motion by switching pages without the push animation.
    private func turn(to newIndex: Int) {
        turnDirection = newIndex > displayedPage ? .trailing : .leading
        if reduceMotion {
            displayedPage = newIndex
        } else {
            withAnimation(.easeInOut(duration: 0.25)) {
                displayedPage = newIndex
            }
        }
    }
}

/// Result of a pagination pass, stamped with its chapter.
private struct PageLayoutState {
    var chapterIndex: Int = -1
    var pages: [[PageSlice]] = []
}

/// Renders one page's slices (top-aligned column).
private struct PageColumn: View {
    let chapter: Chapter
    let slices: [PageSlice]
    let resourceRoot: URL
    let blockSpacing: Double

    var body: some View {
        VStack(alignment: .leading, spacing: blockSpacing) {
            ForEach(validSlices, id: \.self) { slice in
                BlockView(
                    block: chapter.blocks[slice.blockIndex],
                    blockIndex: slice.blockIndex,
                    chapterIndex: chapter.index,
                    resourceRoot: resourceRoot,
                    sentenceSubrange: slice.sentenceRange
                )
            }
            Spacer(minLength: 0)
        }
    }

    /// Stale indices must never trap, even if a layout/chapter mismatch is
    /// ever reintroduced upstream.
    private var validSlices: [PageSlice] {
        slices.filter { chapter.blocks.indices.contains($0.blockIndex) }
    }
}

/// TextKit-based height measurement for sentence runs of a block, used only
/// to split blocks taller than a page. Includes a safety margin because
/// SwiftUI's text layout can differ slightly from TextKit's.
private final class SentenceRunMeasurer {
    private let chapter: Chapter
    private let contentWidth: Double
    private let fontSize: Double
    private var cache: [Key: Double] = [:]

    private struct Key: Hashable {
        var block: Int
        var lo: Int
        var hi: Int
    }

    init(chapter: Chapter, contentWidth: Double, fontSize: Double) {
        self.chapter = chapter
        self.contentWidth = contentWidth
        self.fontSize = fontSize
    }

    func height(blockIndex: Int, sentences: Range<Int>) -> Double {
        let key = Key(block: blockIndex, lo: sentences.lowerBound, hi: sentences.upperBound)
        if let cached = cache[key] { return cached }
        guard chapter.blocks.indices.contains(blockIndex) else { return .infinity }
        let block = chapter.blocks[blockIndex]
        guard sentences.lowerBound >= 0, sentences.upperBound <= block.sentences.count, !sentences.isEmpty else {
            return .infinity
        }
        let startSentence = block.sentences[sentences.lowerBound]
        let endSentence = block.sentences[sentences.upperBound - 1]
        let nsText = block.text as NSString
        let start = startSentence.range.location
        let end = endSentence.range.location + endSentence.range.length
        guard end > start, end <= nsText.length else { return .infinity }
        let text = nsText.substring(with: NSRange(location: start, length: end - start))

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = fontSize * 0.42
        let descriptor = NSFontDescriptor
            .preferredFontDescriptor(forTextStyle: .body)
            .withDesign(.serif) ?? NSFontDescriptor.preferredFontDescriptor(forTextStyle: .body)
        let font = NSFont(descriptor: descriptor, size: fontSize) ?? NSFont.systemFont(ofSize: fontSize)
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .paragraphStyle: paragraph,
        ])
        let bounds = attributed.boundingRect(
            with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        // Generous margin absorbs SwiftUI/TextKit metric differences:
        // overflowing a page clips text, underfilling only wastes space.
        let height = bounds.height * 1.12 + fontSize * 1.5
        cache[key] = height
        return height
    }
}

/// Off-screen measurement of every block's height at the real content width.
private struct MeasuringColumn: View {
    let chapter: Chapter
    let resourceRoot: URL
    let contentWidth: Double
    let blockSpacing: Double
    let onMeasured: ([Int: Double]) -> Void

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
            if heights.count >= chapter.blocks.count {
                onMeasured(heights)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Aggregates per-block measured heights in a single layout pass.
private struct BlockHeightsKey: PreferenceKey {
    static let defaultValue: [Int: Double] = [:]
    static func reduce(value: inout [Int: Double], nextValue: () -> [Int: Double]) {
        value.merge(nextValue()) { _, new in new }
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
