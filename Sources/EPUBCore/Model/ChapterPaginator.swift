import Foundation

/// One run of content on a page: a whole block, or a consecutive range of a
/// block's sentences (used when a block is taller than a page).
public struct PageSlice: Sendable, Equatable, Hashable {
    public var blockIndex: Int
    /// nil = the entire block; otherwise consecutive sentence indices.
    public var sentenceRange: Range<Int>?

    public init(blockIndex: Int, sentenceRange: Range<Int>? = nil) {
        self.blockIndex = blockIndex
        self.sentenceRange = sentenceRange
    }
}

/// Pure sentence-granular pagination.
///
/// Blocks that fit a page are placed whole; blocks taller than a page are
/// split at sentence boundaries so that **every speakable sentence has a
/// deterministic page assignment** — the invariant the paged reader relies
/// on. Splitting uses the caller-supplied `runHeight` measurer, so the
/// algorithm stays pure and unit-testable.
public enum ChapterPaginator {
    public struct BlockLayout: Sendable {
        public var height: Double
        public var sentenceCount: Int

        public init(height: Double, sentenceCount: Int) {
            self.height = height
            self.sentenceCount = sentenceCount
        }
    }

    /// Partitions blocks into pages of at most `pageHeight`.
    /// - `runHeight(block, sentences)`: rendered height of a consecutive
    ///   sentence run of a block (only called for blocks taller than a page).
    /// Returns [] when any block lacks a measurement, so callers can never
    /// paginate against partial data.
    public static func paginate(
        blocks: [BlockLayout],
        pageHeight: Double,
        spacing: Double,
        runHeight: (_ blockIndex: Int, _ sentences: Range<Int>) -> Double
    ) -> [[PageSlice]] {
        guard !blocks.isEmpty, pageHeight > 0 else { return [] }

        var pages: [[PageSlice]] = []
        var current: [PageSlice] = []
        var used = 0.0

        func closePage() {
            if !current.isEmpty {
                pages.append(current)
                current = []
                used = 0
            }
        }

        for (blockIndex, block) in blocks.enumerated() {
            let lead = current.isEmpty ? 0 : spacing

            // Whole block fits on the current page.
            if used + lead + block.height <= pageHeight {
                current.append(PageSlice(blockIndex: blockIndex))
                used += lead + block.height
                continue
            }

            // Whole block fits on a fresh page, or cannot be split.
            if block.height <= pageHeight || block.sentenceCount <= 1 {
                closePage()
                current.append(PageSlice(blockIndex: blockIndex))
                used = block.height
                if block.height > pageHeight {
                    // Oversized unsplittable content gets its own page.
                    closePage()
                }
                continue
            }

            // Tall multi-sentence block: split at sentence boundaries,
            // filling the current page first, then subsequent pages.
            var sentence = 0
            while sentence < block.sentenceCount {
                let runLead = current.isEmpty ? 0 : spacing
                let available = pageHeight - used - runLead

                // Longest run from `sentence` that fits the available space.
                var fitEnd: Int?
                var candidate = sentence + 1
                while candidate <= block.sentenceCount {
                    if runHeight(blockIndex, sentence..<candidate) <= available {
                        fitEnd = candidate
                        candidate += 1
                    } else {
                        break
                    }
                }

                if let fitEnd {
                    current.append(PageSlice(blockIndex: blockIndex, sentenceRange: sentence..<fitEnd))
                    used += runLead + runHeight(blockIndex, sentence..<fitEnd)
                    sentence = fitEnd
                    if sentence < block.sentenceCount {
                        closePage()
                    }
                } else if current.isEmpty {
                    // A single sentence taller than a page: its own page.
                    current.append(PageSlice(blockIndex: blockIndex, sentenceRange: sentence..<(sentence + 1)))
                    closePage()
                    sentence += 1
                } else {
                    closePage()
                }
            }
        }
        closePage()
        return pages
    }

    /// The page containing a semantic position — the paged reader's
    /// authoritative `position → page` lookup. Positions on sentence-less
    /// blocks (images) match their block's slice.
    public static func pageIndex(of position: TextPosition, in pages: [[PageSlice]]) -> Int? {
        for (pageIndex, slices) in pages.enumerated() {
            for slice in slices where slice.blockIndex == position.blockIndex {
                if let range = slice.sentenceRange {
                    if range.contains(position.sentenceIndex) { return pageIndex }
                } else {
                    return pageIndex
                }
            }
        }
        return nil
    }

    /// Convenience for whole-block pagination when no splitting is needed
    /// (kept for tests and simple callers).
    public static func paginate(
        blockHeights: [Int: Double],
        blockCount: Int,
        pageHeight: Double,
        spacing: Double
    ) -> [[Int]] {
        guard blockCount > 0, pageHeight > 0 else { return [] }
        guard (0..<blockCount).allSatisfy({ blockHeights[$0] != nil }) else { return [] }
        let layouts = (0..<blockCount).map {
            BlockLayout(height: blockHeights[$0] ?? 0, sentenceCount: 1)
        }
        let pages = paginate(blocks: layouts, pageHeight: pageHeight, spacing: spacing) { _, _ in .infinity }
        return pages.map { $0.map(\.blockIndex) }
    }
}
