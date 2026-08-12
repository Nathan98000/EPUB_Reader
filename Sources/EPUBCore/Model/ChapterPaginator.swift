import Foundation

/// Pure pagination: partitions a chapter's blocks into viewport-sized pages
/// from measured block heights. Extracted from the paged reader view so the
/// invariants are unit-testable — most importantly, that produced indices are
/// always valid for the chapter they were computed from.
public enum ChapterPaginator {
    /// Greedily fills pages up to `pageHeight`. Every block index in
    /// `0..<blockCount` appears exactly once, in order; a block taller than a
    /// page gets its own page. Returns [] when measurements are incomplete,
    /// so callers can never paginate against partial data.
    public static func paginate(
        blockHeights: [Int: Double],
        blockCount: Int,
        pageHeight: Double,
        spacing: Double
    ) -> [[Int]] {
        guard blockCount > 0, pageHeight > 0 else { return [] }
        guard (0..<blockCount).allSatisfy({ blockHeights[$0] != nil }) else { return [] }

        var pages: [[Int]] = []
        var current: [Int] = []
        var used = 0.0
        for blockIndex in 0..<blockCount {
            let height = blockHeights[blockIndex] ?? 0
            let needed = current.isEmpty ? height : height + spacing
            if !current.isEmpty, used + needed > pageHeight {
                pages.append(current)
                current = [blockIndex]
                used = height
            } else {
                current.append(blockIndex)
                used += needed
            }
        }
        if !current.isEmpty {
            pages.append(current)
        }
        return pages
    }

    /// Inverse mapping: block index → page index.
    public static func pageMap(of pages: [[Int]]) -> [Int: Int] {
        var map: [Int: Int] = [:]
        for (pageIndex, blocks) in pages.enumerated() {
            for block in blocks {
                map[block] = pageIndex
            }
        }
        return map
    }
}
