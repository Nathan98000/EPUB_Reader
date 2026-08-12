import CoreGraphics
import Foundation
import Testing
@testable import EPUBCore

/// Sentence-granular pagination: every sentence must have a deterministic
/// page assignment, including sentences of blocks taller than a page.
@Suite struct SentencePaginationTests {
    private func layout(_ pairs: [(height: Double, sentences: Int)]) -> [ChapterPaginator.BlockLayout] {
        pairs.map { ChapterPaginator.BlockLayout(height: $0.height, sentenceCount: $0.sentences) }
    }

    /// Uniform per-sentence height measurer.
    private func uniform(_ perSentence: Double) -> (Int, Range<Int>) -> Double {
        { _, range in Double(range.count) * perSentence }
    }

    @Test func wholeBlocksFillPagesGreedily() {
        let pages = ChapterPaginator.paginate(
            blocks: layout([(100, 2), (100, 2), (100, 2), (100, 2)]),
            pageHeight: 330, spacing: 10, runHeight: uniform(50)
        )
        #expect(pages.map { $0.map(\.blockIndex) } == [[0, 1, 2], [3]])
        #expect(pages.flatMap { $0 }.allSatisfy { $0.sentenceRange == nil })
    }

    @Test func tallBlockSplitsAtSentenceBoundaries() {
        // Block 1: 10 sentences × 100pt = 1000pt, page height 350.
        let pages = ChapterPaginator.paginate(
            blocks: layout([(200, 1), (1000, 10), (150, 1)]),
            pageHeight: 350, spacing: 10, runHeight: uniform(100)
        )
        // Every sentence of block 1 appears exactly once, in order.
        let slices = pages.flatMap { $0 }.filter { $0.blockIndex == 1 }
        let covered = slices.compactMap(\.sentenceRange).flatMap { Array($0) }
        #expect(covered == Array(0..<10))

        // And every sentence resolves to exactly one page.
        for sentence in 0..<10 {
            let position = TextPosition(chapterIndex: 0, blockIndex: 1, sentenceIndex: sentence)
            #expect(ChapterPaginator.pageIndex(of: position, in: pages) != nil)
        }
    }

    @Test func activeSentenceResolvesToCorrectPage() {
        // Page 0: block 0 (whole, 200) + block 1 sentences 0…0 (100 each, remaining 140→1 sentence)
        let pages = ChapterPaginator.paginate(
            blocks: layout([(200, 1), (1000, 10)]),
            pageHeight: 350, spacing: 10, runHeight: uniform(100)
        )
        let first = TextPosition(chapterIndex: 0, blockIndex: 1, sentenceIndex: 0)
        let last = TextPosition(chapterIndex: 0, blockIndex: 1, sentenceIndex: 9)
        let firstPage = ChapterPaginator.pageIndex(of: first, in: pages)
        let lastPage = ChapterPaginator.pageIndex(of: last, in: pages)
        #expect(firstPage == 0)
        #expect(lastPage == pages.count - 1)
        #expect(pages.count > 2)

        // Sentence crossing into the next run updates the page mapping.
        var previousPage = -1
        for sentence in 0..<10 {
            let page = ChapterPaginator.pageIndex(
                of: TextPosition(chapterIndex: 0, blockIndex: 1, sentenceIndex: sentence),
                in: pages
            )!
            #expect(page >= previousPage) // monotone forward
            previousPage = page
        }
    }

    @Test func repaginationAtDifferentPageHeightsStaysConsistent() {
        // Window resize / font change = new pageHeight; mapping must remain
        // total and in-range for every sentence at every size.
        let blocks = layout([(300, 3), (900, 9), (120, 1), (450, 5)])
        for pageHeight in [250.0, 400.0, 700.0, 1200.0] {
            let pages = ChapterPaginator.paginate(
                blocks: blocks, pageHeight: pageHeight, spacing: 12, runHeight: uniform(100)
            )
            #expect(!pages.isEmpty)
            for (blockIndex, block) in blocks.enumerated() {
                for sentence in 0..<max(block.sentenceCount, 1) {
                    let position = TextPosition(chapterIndex: 0, blockIndex: blockIndex, sentenceIndex: sentence)
                    let page = ChapterPaginator.pageIndex(of: position, in: pages)
                    #expect(page != nil && pages.indices.contains(page!))
                }
            }
        }
    }

    @Test func imageBlockResolvesByBlockIndex() {
        let pages = ChapterPaginator.paginate(
            blocks: layout([(100, 1), (420, 0), (100, 1)]), // sentence-less image block
            pageHeight: 500, spacing: 10, runHeight: uniform(50)
        )
        let position = TextPosition(chapterIndex: 0, blockIndex: 1, sentenceIndex: 0)
        #expect(ChapterPaginator.pageIndex(of: position, in: pages) != nil)
    }

    @Test func singleSentenceTallerThanPageGetsOwnPage() {
        let pages = ChapterPaginator.paginate(
            blocks: layout([(100, 1), (900, 2)]),
            pageHeight: 300, spacing: 10, runHeight: uniform(450)
        )
        for sentence in 0..<2 {
            let position = TextPosition(chapterIndex: 0, blockIndex: 1, sentenceIndex: sentence)
            #expect(ChapterPaginator.pageIndex(of: position, in: pages) != nil)
        }
    }
}

/// The pure viewport-follow decisions behind Auto-Advance.
@Suite struct FollowPolicyTests {
    let viewport = CGRect(x: 0, y: 0, width: 700, height: 800)

    // MARK: Continuous

    @Test func comfortablyVisibleBlockDoesNotScroll() {
        let frame = CGRect(x: 48, y: 200, width: 600, height: 120)
        #expect(!ScrollFollowPolicy.shouldScroll(blockFrame: frame, viewport: viewport))
    }

    @Test func blockLeavingLowerReadingAreaScrolls() {
        let frame = CGRect(x: 48, y: 700, width: 600, height: 120)
        #expect(ScrollFollowPolicy.shouldScroll(blockFrame: frame, viewport: viewport))
    }

    @Test func blockAboveViewportScrolls() {
        let frame = CGRect(x: 48, y: -300, width: 600, height: 120)
        #expect(ScrollFollowPolicy.shouldScroll(blockFrame: frame, viewport: viewport))
    }

    @Test func unknownFrameScrolls() {
        #expect(ScrollFollowPolicy.shouldScroll(blockFrame: nil, viewport: viewport))
    }

    @Test func tallBlockCountsAsVisibleWhileTopInZone() {
        let tall = CGRect(x: 48, y: 100, width: 600, height: 2000)
        #expect(!ScrollFollowPolicy.shouldScroll(blockFrame: tall, viewport: viewport))
        let scrolledPast = CGRect(x: 48, y: -900, width: 600, height: 2000)
        #expect(ScrollFollowPolicy.shouldScroll(blockFrame: scrolledPast, viewport: viewport))
    }

    // MARK: Paged

    @Test func autoAdvanceOnFollowsCursorPage() {
        #expect(PageFollowPolicy.displayedPage(
            cursorPage: 4, currentPage: 1, pageCount: 6, autoAdvance: true, manualHold: false
        ) == 4)
    }

    @Test func autoAdvanceOffNeverMovesPages() {
        #expect(PageFollowPolicy.displayedPage(
            cursorPage: 4, currentPage: 1, pageCount: 6, autoAdvance: false, manualHold: false
        ) == 1)
    }

    @Test func manualHoldSuspendsFollowing() {
        #expect(PageFollowPolicy.displayedPage(
            cursorPage: 4, currentPage: 2, pageCount: 6, autoAdvance: true, manualHold: true
        ) == 2)
    }

    @Test func pendingLayoutKeepsCurrentPage() {
        #expect(PageFollowPolicy.displayedPage(
            cursorPage: nil, currentPage: 3, pageCount: 6, autoAdvance: true, manualHold: false
        ) == 3)
    }

    @Test func pageIndexClampedToNewLayout() {
        #expect(PageFollowPolicy.displayedPage(
            cursorPage: nil, currentPage: 9, pageCount: 4, autoAdvance: false, manualHold: false
        ) == 3)
        #expect(PageFollowPolicy.displayedPage(
            cursorPage: 9, currentPage: 0, pageCount: 4, autoAdvance: true, manualHold: false
        ) == 3)
    }
}
