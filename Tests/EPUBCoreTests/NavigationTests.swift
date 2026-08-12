import Foundation
import Testing
@testable import EPUBCore

/// Builds a small synthetic book for navigation tests:
/// chapter 0: heading(1 sentence), paragraph(3 sentences), image(0), paragraph(2)
/// chapter 1: (entirely empty — no sentences at all)
/// chapter 2: paragraph(1), table(1, skippable), paragraph(2)
private func makeChapters() -> [Chapter] {
    let segmenter = SentenceSegmenter()

    func block(_ kind: BlockKind, _ text: String) -> Block {
        var b = Block(kind: kind, text: text)
        b.sentences = segmenter.segment(text)
        return b
    }

    let c0 = Chapter(index: 0, href: "c0.xhtml", title: "One", blocks: [
        block(.heading(level: 1), "Chapter One."),
        block(.paragraph, "First sentence. Second sentence. Third sentence."),
        Block(kind: .image, text: "", imagePath: "x.png"),
        block(.paragraph, "Fourth sentence. Fifth sentence."),
    ])
    let c1 = Chapter(index: 1, href: "c1.xhtml", title: "Empty", blocks: [
        Block(kind: .image, text: "", imagePath: "y.png"),
    ])
    let c2 = Chapter(index: 2, href: "c2.xhtml", title: "Three", blocks: [
        block(.paragraph, "Alpha."),
        block(.table, "Name, Age."),
        block(.paragraph, "Beta. Gamma."),
    ])
    return [c0, c1, c2]
}

@Suite struct BookNavigatorTests {
    let nav = BookNavigator(chapters: makeChapters())

    private func pos(_ c: Int, _ b: Int, _ s: Int) -> TextPosition {
        TextPosition(chapterIndex: c, blockIndex: b, sentenceIndex: s)
    }

    // MARK: Sentence movement

    @Test func nextSentenceWithinBlock() {
        #expect(nav.nextSentence(after: pos(0, 1, 0)) == pos(0, 1, 1))
    }

    @Test func nextSentenceCrossesBlockAndSkipsImage() {
        // Last sentence of block 1 → skips image block 2 → block 3.
        #expect(nav.nextSentence(after: pos(0, 1, 2)) == pos(0, 3, 0))
    }

    @Test func nextSentenceCrossesChapterAndSkipsEmptyChapter() {
        // Last sentence of chapter 0 → chapter 1 has no sentences → chapter 2.
        #expect(nav.nextSentence(after: pos(0, 3, 1)) == pos(2, 0, 0))
    }

    @Test func nextSentenceAtEndOfBookIsNil() {
        #expect(nav.nextSentence(after: pos(2, 2, 1)) == nil)
    }

    @Test func previousSentenceWithinBlock() {
        #expect(nav.previousSentence(before: pos(0, 1, 2)) == pos(0, 1, 1))
    }

    @Test func previousSentenceCrossesToLastSentenceOfPreviousBlock() {
        #expect(nav.previousSentence(before: pos(0, 3, 0)) == pos(0, 1, 2))
    }

    @Test func previousSentenceCrossesChapterBackwardsOverEmptyChapter() {
        #expect(nav.previousSentence(before: pos(2, 0, 0)) == pos(0, 3, 1))
    }

    @Test func previousSentenceAtStartOfBookIsNil() {
        #expect(nav.previousSentence(before: pos(0, 0, 0)) == nil)
    }

    // MARK: Paragraph movement

    @Test func nextParagraphSkipsSentencelessBlocks() {
        #expect(nav.nextParagraph(after: pos(0, 1, 0)) == pos(0, 3, 0))
    }

    @Test func previousParagraphMidBlockSnapsToBlockStart() {
        #expect(nav.previousParagraph(before: pos(0, 1, 2)) == pos(0, 1, 0))
    }

    @Test func previousParagraphAtBlockStartGoesToPreviousBlock() {
        #expect(nav.previousParagraph(before: pos(0, 1, 0)) == pos(0, 0, 0))
    }

    @Test func paragraphMovementAcrossChapters() {
        #expect(nav.nextParagraph(after: pos(0, 3, 0)) == pos(2, 0, 0))
        #expect(nav.previousParagraph(before: pos(2, 0, 0)) == pos(0, 3, 0))
    }

    // MARK: Chapter movement

    @Test func chapterStartSkipsLeadingSentencelessBlocks() {
        #expect(nav.chapterStart(0) == pos(0, 0, 0))
        #expect(nav.chapterStart(1) == nil) // wholly empty chapter
        #expect(nav.chapterStart(2) == pos(2, 0, 0))
    }

    @Test func nextChapterStartSkipsEmptyChapters() {
        #expect(nav.nextChapterStart(after: 0) == pos(2, 0, 0))
        #expect(nav.nextChapterStart(after: 2) == nil)
    }

    @Test func previousChapterStartSkipsEmptyChapters() {
        #expect(nav.previousChapterStart(before: 2) == pos(0, 0, 0))
        #expect(nav.previousChapterStart(before: 0) == nil)
    }

    // MARK: Validity and clamping

    @Test func validity() {
        #expect(nav.isValid(pos(0, 1, 2)))
        #expect(!nav.isValid(pos(0, 2, 0))) // image block has no sentences
        #expect(!nav.isValid(pos(1, 0, 0))) // empty chapter
        #expect(!nav.isValid(pos(9, 0, 0)))
        #expect(!nav.isValid(pos(0, 1, 99)))
    }

    @Test func clampRepairsInvalidPositions() {
        #expect(nav.clamp(pos(0, 2, 0)) == pos(0, 3, 0))   // image → next real block
        #expect(nav.clamp(pos(0, 1, 99)) == pos(0, 1, 2))  // sentence overflow → last
        #expect(nav.clamp(pos(9, 0, 0)) == pos(0, 0, 0))   // bad chapter → book start
        #expect(nav.clamp(pos(0, 99, 0)) == pos(0, 3, 0))  // block overflow → last real block
        #expect(nav.clamp(pos(0, 1, 1)) == pos(0, 1, 1))   // valid → unchanged
    }
}

@Suite struct SpeechQueueBuilderTests {
    let builder = SpeechQueueBuilder()
    let chapters = makeChapters()

    @Test func oneItemPerVisibleSentence() {
        let items = builder.buildItems(for: chapters[0], settings: SkipSettings(), pronunciationRules: [])
        // 1 heading + 3 + 2 sentences; image contributes nothing.
        #expect(items.count == 6)
        #expect(items.allSatisfy { !$0.speechText.isEmpty })
    }

    @Test func skippedBlocksKeepItemsButLoseSpeech() {
        var skip = SkipSettings()
        skip.skipTables = true
        let items = builder.buildItems(for: chapters[2], settings: skip, pronunciationRules: [])
        #expect(items.count == 4) // Alpha + table row + Beta + Gamma
        let tableItem = items[1]
        #expect(tableItem.position.blockIndex == 1)
        #expect(tableItem.speechText.isEmpty)
        #expect(!items[0].speechText.isEmpty)
    }

    @Test func itemIndexExactAndNearest() {
        let items = builder.buildItems(for: chapters[0], settings: SkipSettings(), pronunciationRules: [])
        let exact = builder.itemIndex(
            for: TextPosition(chapterIndex: 0, blockIndex: 1, sentenceIndex: 1), in: items
        )
        #expect(exact == 2)
        // Position on the sentence-less image block resolves to the next item.
        let nearest = builder.itemIndex(
            for: TextPosition(chapterIndex: 0, blockIndex: 2, sentenceIndex: 0), in: items
        )
        #expect(items[nearest!].position.blockIndex == 3)
        // Past the end clamps to the last item.
        let past = builder.itemIndex(
            for: TextPosition(chapterIndex: 0, blockIndex: 99, sentenceIndex: 0), in: items
        )
        #expect(past == items.count - 1)
        #expect(builder.itemIndex(for: .start, in: []) == nil)
    }

    @Test func firstSpeakableSkipsUnspeakableItems() {
        var skip = SkipSettings()
        skip.skipTables = true
        let items = builder.buildItems(for: chapters[2], settings: skip, pronunciationRules: [])
        // From the table item (index 1) the first speakable is Beta (index 2).
        #expect(builder.firstSpeakableIndex(from: 1, in: items) == 2)
        #expect(builder.firstSpeakableIndex(from: 0, in: items) == 0)
        #expect(builder.firstSpeakableIndex(from: items.count, in: items) == nil)
    }

    @Test func pronunciationRulesApplyToSpeechOnly() {
        let rules = [PronunciationRule(written: "Alpha", spoken: "AL-fah")]
        let items = builder.buildItems(for: chapters[2], settings: SkipSettings(), pronunciationRules: rules)
        #expect(items[0].speechText == "AL-fah.")
        #expect(chapters[2].blocks[0].text == "Alpha.") // display untouched
    }

    @Test func positionsCarryRecoveryMetadata() {
        let items = builder.buildItems(for: chapters[0], settings: SkipSettings(), pronunciationRules: [])
        #expect(items.allSatisfy { $0.position.chapterHref == "c0.xhtml" })
        #expect(items[1].position.sentencePrefix == "First sentence.")
    }

    @Test func positionEqualityIsSemanticOnly() {
        // Regression: recovery metadata must not affect identity — the player
        // compares navigator-produced (bare) and queue-produced (enriched)
        // positions for the same sentence.
        let bare = TextPosition(chapterIndex: 1, blockIndex: 2, sentenceIndex: 3)
        let enriched = TextPosition(
            chapterIndex: 1, blockIndex: 2, sentenceIndex: 3,
            chapterHref: "c1.xhtml", sentencePrefix: "Some sentence"
        )
        #expect(bare == enriched)
        #expect(bare.hashValue == enriched.hashValue)
        #expect(bare != TextPosition(chapterIndex: 1, blockIndex: 2, sentenceIndex: 4))
    }
}
