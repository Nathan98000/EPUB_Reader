import Foundation

/// Which content counts toward the displayed reading progress.
public enum ProgressScope: String, Sendable, Codable, CaseIterable {
    /// Every spine section, front and back matter included.
    case entireBook
    /// Only sections classified as main content: back matter (notes,
    /// references, index, appendices, …) and decorative front matter are
    /// excluded from the denominator. Position clamps to 0%/100% outside
    /// the main range — entering back matter never exceeds or reduces 100%.
    case mainContentOnly
}

/// Stable, semantic progress: percentage of sentences at or before the cursor
/// out of the counted sentence total. Depends only on the book structure and
/// the semantic cursor — never on window size, font size, or pagination.
public struct ProgressCalculator: Sendable {
    /// Per-chapter sentence count and whether it counts for each scope.
    private struct Entry {
        var sentenceCount: Int
        var isMain: Bool
        var cumulativeAll: Int
        var cumulativeMain: Int
    }

    private var entries: [Entry] = []
    private var totalAll = 0
    private var totalMain = 0
    private let chapters: [Chapter]

    public init(chapters: [Chapter]) {
        self.chapters = chapters
        var runningAll = 0
        var runningMain = 0
        for chapter in chapters {
            let count = chapter.sentenceCount
            let isMain = chapter.role.countsAsMainContent
            entries.append(Entry(
                sentenceCount: count,
                isMain: isMain,
                cumulativeAll: runningAll,
                cumulativeMain: runningMain
            ))
            runningAll += count
            if isMain { runningMain += count }
        }
        totalAll = runningAll
        totalMain = runningMain
    }

    /// Progress in 0.0–1.0 for a cursor position under the given scope.
    public func progress(at position: TextPosition, scope: ProgressScope) -> Double {
        guard entries.indices.contains(position.chapterIndex) else { return 0 }
        let entry = entries[position.chapterIndex]
        let within = sentencesBefore(position)

        switch scope {
        case .entireBook:
            guard totalAll > 0 else { return 0 }
            return min(1, Double(entry.cumulativeAll + within) / Double(totalAll))

        case .mainContentOnly:
            // No identifiable main content: fall back to the whole book.
            guard totalMain > 0 else {
                return progress(at: position, scope: .entireBook)
            }
            if entry.isMain {
                return min(1, Double(entry.cumulativeMain + within) / Double(totalMain))
            }
            // In excluded material: 100% once past the last main section,
            // 0% before the first, and frozen at the surrounding boundary
            // in between (never drops, never exceeds 100%).
            return min(1, Double(entry.cumulativeMain) / Double(totalMain))
        }
    }

    /// Sentences of the cursor's chapter strictly before the cursor.
    private func sentencesBefore(_ position: TextPosition) -> Int {
        guard chapters.indices.contains(position.chapterIndex) else { return 0 }
        let blocks = chapters[position.chapterIndex].blocks
        var count = 0
        for (blockIndex, block) in blocks.enumerated() {
            if blockIndex < position.blockIndex {
                count += block.sentences.count
            } else if blockIndex == position.blockIndex {
                count += min(position.sentenceIndex, max(block.sentences.count - 1, 0))
            }
        }
        return count
    }
}
