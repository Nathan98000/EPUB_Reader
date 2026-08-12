import Foundation
import Testing
@testable import EPUBCore

@Suite struct ChapterPaginatorTests {
    private func heights(_ values: [Double]) -> [Int: Double] {
        Dictionary(uniqueKeysWithValues: values.enumerated().map { ($0.offset, $0.element) })
    }

    @Test func everyBlockAppearsExactlyOnceInOrder() {
        let pages = ChapterPaginator.paginate(
            blockHeights: heights([100, 200, 150, 300, 50, 120]),
            blockCount: 6, pageHeight: 400, spacing: 10
        )
        #expect(pages.flatMap { $0 } == [0, 1, 2, 3, 4, 5])
    }

    /// Regression for the launch crash: produced indices must always be valid
    /// for the block count they were computed from — and callers can verify a
    /// layout belongs to a chapter before rendering.
    @Test func indicesAreAlwaysWithinBlockCount() {
        for blockCount in [1, 3, 7, 40] {
            let pages = ChapterPaginator.paginate(
                blockHeights: heights(Array(repeating: 90, count: blockCount)),
                blockCount: blockCount, pageHeight: 250, spacing: 12
            )
            #expect(pages.flatMap { $0 }.allSatisfy { (0..<blockCount).contains($0) })
            #expect(pages.flatMap { $0 }.count == blockCount)
        }
    }

    /// Regression: measurements from a *different* (larger) chapter must never
    /// produce a layout — incomplete coverage returns no pages instead of
    /// paginating against partial data.
    @Test func incompleteOrForeignMeasurementsProduceNoPages() {
        // Heights measured for a 3-block chapter, applied to a 6-block chapter.
        let stale = heights([100, 100, 100])
        #expect(ChapterPaginator.paginate(blockHeights: stale, blockCount: 6, pageHeight: 400, spacing: 10).isEmpty)
        // Extra stale keys beyond blockCount are harmless: only 0..<count used.
        var union = heights([100, 100, 100])
        union[10] = 500
        union[11] = 500
        let pages = ChapterPaginator.paginate(blockHeights: union, blockCount: 3, pageHeight: 400, spacing: 10)
        #expect(pages.flatMap { $0 } == [0, 1, 2])
    }

    @Test func greedyFillRespectsPageHeight() {
        // 3×100 + 2×10 spacing = 320 fits in 330; the fourth block starts page 2.
        let pages = ChapterPaginator.paginate(
            blockHeights: heights([100, 100, 100, 100]),
            blockCount: 4, pageHeight: 330, spacing: 10
        )
        #expect(pages == [[0, 1, 2], [3]])
    }

    @Test func oversizedBlockGetsItsOwnPage() {
        let pages = ChapterPaginator.paginate(
            blockHeights: heights([50, 900, 50]),
            blockCount: 3, pageHeight: 400, spacing: 10
        )
        #expect(pages == [[0], [1], [2]])
    }

    @Test func degenerateInputs() {
        #expect(ChapterPaginator.paginate(blockHeights: [:], blockCount: 0, pageHeight: 400, spacing: 10).isEmpty)
        #expect(ChapterPaginator.paginate(blockHeights: heights([10]), blockCount: 1, pageHeight: 0, spacing: 10).isEmpty)
    }

    @Test func pageMapInvertsPages() {
        let pages = [[0, 1], [2], [3, 4]]
        let map = ChapterPaginator.pageMap(of: pages)
        #expect(map == [0: 0, 1: 0, 2: 1, 3: 2, 4: 2])
    }
}
