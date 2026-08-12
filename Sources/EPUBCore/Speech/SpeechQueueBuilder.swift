import Foundation

/// One speakable unit: a sentence with its durable position and the prepared
/// (skip-filtered, pronunciation-substituted, normalized) speech text.
/// `speechText` is empty for sentences that are visible but not spoken.
public struct SpeechItem: Sendable, Equatable {
    public var position: TextPosition
    public var speechText: String

    public init(position: TextPosition, speechText: String) {
        self.position = position
        self.speechText = speechText
    }
}

/// Builds the per-chapter speech queue from the book structure and the
/// user's current skip settings and pronunciation rules. Every sentence in
/// the chapter gets exactly one item (possibly unspeakable), so queue indices
/// map 1:1 onto visible sentence positions.
public struct SpeechQueueBuilder: Sendable {
    private let preprocessor = SpeechPreprocessor()

    public init() {}

    public func buildItems(
        for chapter: Chapter,
        settings: SkipSettings,
        pronunciationRules: [PronunciationRule]
    ) -> [SpeechItem] {
        var items: [SpeechItem] = []
        for (blockIndex, block) in chapter.blocks.enumerated() {
            let blockSkipped = preprocessor.shouldSkipBlock(block, settings: settings)
            for (sentenceIndex, sentence) in block.sentences.enumerated() {
                let position = TextPosition(
                    chapterIndex: chapter.index,
                    blockIndex: blockIndex,
                    sentenceIndex: sentenceIndex,
                    chapterHref: chapter.href,
                    sentencePrefix: String(sentence.text.prefix(48))
                )
                let speech = blockSkipped ? nil : preprocessor.speechText(
                    for: sentence,
                    in: block,
                    settings: settings,
                    pronunciationRules: pronunciationRules
                )
                items.append(SpeechItem(position: position, speechText: speech ?? ""))
            }
        }
        return items
    }

    /// Index of the queue item for a position, or the nearest item at or
    /// after it, clamped to the final item. nil only for an empty queue.
    public func itemIndex(for position: TextPosition, in items: [SpeechItem]) -> Int? {
        guard !items.isEmpty else { return nil }
        if let exact = items.firstIndex(where: {
            $0.position.blockIndex == position.blockIndex
                && $0.position.sentenceIndex == position.sentenceIndex
        }) {
            return exact
        }
        if let after = items.firstIndex(where: {
            $0.position.blockIndex > position.blockIndex
                || ($0.position.blockIndex == position.blockIndex
                    && $0.position.sentenceIndex >= position.sentenceIndex)
        }) {
            return after
        }
        return items.count - 1
    }

    /// Index of the first *speakable* item at or after `index`.
    public func firstSpeakableIndex(from index: Int, in items: [SpeechItem]) -> Int? {
        guard index >= 0 else { return nil }
        var i = index
        while i < items.count {
            if !items[i].speechText.isEmpty { return i }
            i += 1
        }
        return nil
    }
}
