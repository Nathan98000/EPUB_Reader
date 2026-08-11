import Foundation

/// User-controlled content-skipping switches. All default to "speak everything".
public struct SkipSettings: Sendable, Codable, Equatable {
    public var skipFootnotes = false
    public var skipEndnotes = false
    public var skipCitations = false
    public var skipTables = false
    public var skipImageCaptions = false
    public var skipReferences = false

    public init() {}
}

/// Transforms display text into speech text: skip-rule filtering, pronunciation
/// substitution, and final normalization. Display text is never modified here —
/// this pipeline only produces what the TTS engine hears.
public struct SpeechPreprocessor: Sendable {
    private let citationDetector = CitationDetector()

    public init() {}

    /// Whether an entire block should be skipped during narration.
    public func shouldSkipBlock(_ block: Block, settings: SkipSettings) -> Bool {
        if settings.skipReferences, block.isInReferenceSection { return true }
        switch block.kind {
        case .footnote:
            return settings.skipFootnotes || settings.skipEndnotes
        case .table:
            return settings.skipTables || block.text.isEmpty
        case .imageCaption:
            return settings.skipImageCaptions
        case .image:
            return true
        default:
            return false
        }
    }

    /// Produces the text to actually speak for one sentence, or nil when the
    /// sentence has nothing speakable left.
    public func speechText(
        for sentence: Sentence,
        in block: Block,
        settings: SkipSettings,
        pronunciationRules: [PronunciationRule]
    ) -> String? {
        var text = sentence.text

        // Remove footnote/endnote reference markers (superscript numbers).
        if settings.skipFootnotes || settings.skipEndnotes {
            text = removing(ranges: block.noteMarkerRanges, from: sentence, blockText: block.text)
        }

        // Remove recognized citations.
        if settings.skipCitations {
            let ranges = citationDetector.citationRanges(in: text)
            text = removing(utf16Ranges: ranges, from: text)
        }

        // Pronunciation substitutions (speech only).
        text = PronunciationApplier.apply(pronunciationRules, to: text)

        // Final normalization for the TTS engine.
        text = normalize(text)
        return text.isEmpty ? nil : text
    }

    /// Removes the block-level marker ranges that fall inside this sentence.
    private func removing(ranges: [NSRange], from sentence: Sentence, blockText: String) -> String {
        guard !ranges.isEmpty else { return sentence.text }
        let local = ranges.compactMap { range -> NSRange? in
            let intersection = NSIntersectionRange(range, sentence.range)
            guard intersection.length > 0 else { return nil }
            return NSRange(location: intersection.location - sentence.range.location, length: intersection.length)
        }
        return removing(utf16Ranges: local, from: sentence.text)
    }

    private func removing(utf16Ranges: [NSRange], from text: String) -> String {
        guard !utf16Ranges.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for range in utf16Ranges.sorted(by: { $0.location > $1.location }) {
            guard range.location >= 0, range.location + range.length <= mutable.length else { continue }
            mutable.replaceCharacters(in: range, with: "")
        }
        return mutable as String
    }

    /// Speech-facing cleanup that would be wrong to show but helps the engine.
    public func normalize(_ text: String) -> String {
        var result = text
        result = result.replacing("\u{00AD}", with: "")        // soft hyphens
        result = result.replacing(/\(\s*\)|\[\s*\]/, with: "") // emptied brackets after removals
        result = result.replacing(/\s+/, with: " ")            // collapsed whitespace
        result = result.replacing(/\s+([,.;:!?])/, with: { match in String(match.output.1) })
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
