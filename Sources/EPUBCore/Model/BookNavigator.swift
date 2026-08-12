import Foundation

/// Pure navigation semantics over a parsed book's structure.
///
/// All movement is defined against the *book* (every block that has
/// sentences), not the speech queue, so navigation works identically whether
/// or not content is being skipped from narration. Returns nil at book
/// boundaries instead of wrapping or teleporting.
public struct BookNavigator: Sendable {
    private let chapters: [Chapter]

    public init(book: ParsedBook) {
        self.chapters = book.chapters
    }

    public init(chapters: [Chapter]) {
        self.chapters = chapters
    }

    // MARK: - Validity

    /// True when the position resolves to an existing sentence.
    public func isValid(_ position: TextPosition) -> Bool {
        guard chapters.indices.contains(position.chapterIndex) else { return false }
        let blocks = chapters[position.chapterIndex].blocks
        guard blocks.indices.contains(position.blockIndex) else { return false }
        return blocks[position.blockIndex].sentences.indices.contains(position.sentenceIndex)
    }

    /// Clamps any position to the nearest valid sentence position
    /// (same chapter if possible, else the start of the book).
    public func clamp(_ position: TextPosition) -> TextPosition {
        if isValid(position) { return position }
        guard chapters.indices.contains(position.chapterIndex) else {
            return chapterStart(0) ?? TextPosition.start
        }
        let blocks = chapters[position.chapterIndex].blocks
        // Nearest sentence-bearing block at or after the requested block.
        if let blockIndex = blocks.indices.first(where: { $0 >= position.blockIndex && !blocks[$0].sentences.isEmpty }) {
            let sentenceIndex = blockIndex == position.blockIndex
                ? min(position.sentenceIndex, blocks[blockIndex].sentences.count - 1)
                : 0
            return TextPosition(chapterIndex: position.chapterIndex, blockIndex: blockIndex, sentenceIndex: sentenceIndex)
        }
        // Else nearest before.
        if let blockIndex = blocks.indices.reversed().first(where: { $0 < position.blockIndex && !blocks[$0].sentences.isEmpty }) {
            return TextPosition(chapterIndex: position.chapterIndex, blockIndex: blockIndex, sentenceIndex: 0)
        }
        return chapterStart(position.chapterIndex) ?? chapterStart(0) ?? .start
    }

    // MARK: - Sentence movement

    /// The next sentence in reading order, crossing block and chapter
    /// boundaries. nil at the end of the book.
    public func nextSentence(after position: TextPosition) -> TextPosition? {
        guard isValid(position) else { return nil }
        let chapter = chapters[position.chapterIndex]
        let block = chapter.blocks[position.blockIndex]
        if position.sentenceIndex + 1 < block.sentences.count {
            return TextPosition(
                chapterIndex: position.chapterIndex,
                blockIndex: position.blockIndex,
                sentenceIndex: position.sentenceIndex + 1
            )
        }
        return nextBlockStart(chapterIndex: position.chapterIndex, blockIndex: position.blockIndex)
    }

    /// The previous sentence in reading order. nil at the start of the book.
    public func previousSentence(before position: TextPosition) -> TextPosition? {
        guard isValid(position) else { return nil }
        if position.sentenceIndex > 0 {
            return TextPosition(
                chapterIndex: position.chapterIndex,
                blockIndex: position.blockIndex,
                sentenceIndex: position.sentenceIndex - 1
            )
        }
        guard let previous = previousBlockPosition(chapterIndex: position.chapterIndex, blockIndex: position.blockIndex) else {
            return nil
        }
        let sentences = chapters[previous.chapterIndex].blocks[previous.blockIndex].sentences
        return TextPosition(
            chapterIndex: previous.chapterIndex,
            blockIndex: previous.blockIndex,
            sentenceIndex: max(sentences.count - 1, 0)
        )
    }

    // MARK: - Paragraph (block) movement

    /// First sentence of the next sentence-bearing block. nil at end of book.
    public func nextParagraph(after position: TextPosition) -> TextPosition? {
        nextBlockStart(chapterIndex: position.chapterIndex, blockIndex: position.blockIndex)
    }

    /// First sentence of the previous sentence-bearing block, or of the
    /// current block when the cursor is mid-block. nil at start of book.
    public func previousParagraph(before position: TextPosition) -> TextPosition? {
        // Mid-block → snap to the block start first (audiobook convention).
        if position.sentenceIndex > 0, isValid(position) {
            return TextPosition(chapterIndex: position.chapterIndex, blockIndex: position.blockIndex, sentenceIndex: 0)
        }
        return previousBlockPosition(chapterIndex: position.chapterIndex, blockIndex: position.blockIndex).map {
            TextPosition(chapterIndex: $0.chapterIndex, blockIndex: $0.blockIndex, sentenceIndex: 0)
        }
    }

    // MARK: - Chapter movement

    /// First sentence position of a chapter; skips leading sentence-less
    /// blocks; returns nil for empty/out-of-range chapters.
    public func chapterStart(_ chapterIndex: Int) -> TextPosition? {
        guard chapters.indices.contains(chapterIndex) else { return nil }
        let blocks = chapters[chapterIndex].blocks
        guard let blockIndex = blocks.firstIndex(where: { !$0.sentences.isEmpty }) else { return nil }
        return TextPosition(chapterIndex: chapterIndex, blockIndex: blockIndex, sentenceIndex: 0)
    }

    /// Start of the next non-empty chapter. nil at end of book.
    public func nextChapterStart(after chapterIndex: Int) -> TextPosition? {
        var index = chapterIndex + 1
        while index < chapters.count {
            if let start = chapterStart(index) { return start }
            index += 1
        }
        return nil
    }

    /// Start of the previous non-empty chapter. nil at start of book.
    public func previousChapterStart(before chapterIndex: Int) -> TextPosition? {
        var index = chapterIndex - 1
        while index >= 0 {
            if let start = chapterStart(index) { return start }
            index -= 1
        }
        return nil
    }

    // MARK: - Internals

    private func nextBlockStart(chapterIndex: Int, blockIndex: Int) -> TextPosition? {
        var c = chapterIndex
        var b = blockIndex + 1
        while c < chapters.count {
            let blocks = chapters[c].blocks
            while b < blocks.count {
                if !blocks[b].sentences.isEmpty {
                    return TextPosition(chapterIndex: c, blockIndex: b, sentenceIndex: 0)
                }
                b += 1
            }
            c += 1
            b = 0
        }
        return nil
    }

    private func previousBlockPosition(chapterIndex: Int, blockIndex: Int) -> (chapterIndex: Int, blockIndex: Int)? {
        var c = chapterIndex
        var b = blockIndex - 1
        while c >= 0 {
            let blocks = chapters[c].blocks
            while b >= 0 {
                if blocks.indices.contains(b), !blocks[b].sentences.isEmpty {
                    return (c, b)
                }
                b -= 1
            }
            c -= 1
            b = c >= 0 ? chapters[c].blocks.count - 1 : 0
        }
        return nil
    }
}
