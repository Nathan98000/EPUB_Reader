import Foundation

/// Maps a semantic position to the table-of-contents entry the reader is
/// actually inside.
///
/// Spine documents often contain many TOC chapters (Gutenberg-style omnibus
/// files put a dozen chapters in one XHTML document, addressed by fragment
/// anchors). Displaying the spine document's title is then misleading; the
/// correct label is the nearest TOC entry at or before the cursor, resolved
/// through its fragment anchor's block position.
public struct TOCResolver: Sendable {
    /// One entry's anchored location: chapter (spine) index + block index.
    private struct Landmark {
        var entryID: Int
        var chapterIndex: Int
        var blockIndex: Int
    }

    /// All resolvable entries in reading order.
    private var landmarks: [Landmark] = []
    private let entriesByID: [Int: TOCEntry]

    public init(book: ParsedBook) {
        entriesByID = Dictionary(
            book.tableOfContents.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for entry in book.tableOfContents {
            guard let chapterIndex = entry.chapterIndex,
                  book.chapters.indices.contains(chapterIndex) else { continue }
            var blockIndex = 0
            if let fragment = entry.fragment {
                guard let anchored = book.chapters[chapterIndex].blocks.firstIndex(where: { $0.anchorIDs.contains(fragment) }) else {
                    // Unresolvable anchor: skip rather than mislabel a range.
                    continue
                }
                blockIndex = anchored
            }
            landmarks.append(Landmark(entryID: entry.id, chapterIndex: chapterIndex, blockIndex: blockIndex))
        }
        // Reading order; stable for entries sharing a location.
        landmarks.sort {
            if $0.chapterIndex != $1.chapterIndex { return $0.chapterIndex < $1.chapterIndex }
            if $0.blockIndex != $1.blockIndex { return $0.blockIndex < $1.blockIndex }
            return $0.entryID < $1.entryID
        }
    }

    /// The entry whose section contains `position`: the last entry at or
    /// before it in reading order. nil when the book has no resolvable TOC
    /// or the position precedes the first entry.
    public func entry(for position: TextPosition) -> TOCEntry? {
        var best: Landmark?
        for landmark in landmarks {
            if landmark.chapterIndex < position.chapterIndex
                || (landmark.chapterIndex == position.chapterIndex && landmark.blockIndex <= position.blockIndex) {
                best = landmark
            } else {
                break
            }
        }
        return best.flatMap { entriesByID[$0.entryID] }
    }

    /// Display title for a position: the containing TOC entry's title, falling
    /// back to the spine chapter's own title.
    public func title(for position: TextPosition, in book: ParsedBook) -> String {
        if let entry = entry(for: position) {
            return entry.title
        }
        guard book.chapters.indices.contains(position.chapterIndex) else { return "" }
        return book.chapters[position.chapterIndex].title
    }
}
