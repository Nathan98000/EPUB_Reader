import Foundation
import NaturalLanguage

/// Linguistic sentence segmentation built on NLTokenizer, with a merge pass for
/// the cases NLTokenizer gets wrong (single-letter initials like "J. R. Tolkien").
public struct SentenceSegmenter: Sendable {
    public init() {}

    /// Splits display text into sentences, ignoring annotation markers
    /// (footnote superscripts and similar) during linguistic segmentation.
    ///
    /// Markers are document annotations, not sentence text: "First.¹ Second."
    /// must yield two sentences even though the marker sits between the
    /// period and the next capital. Segmentation runs on a *linguistic* copy
    /// of the text with the marker ranges removed, and the resulting sentence
    /// boundaries are mapped back to display coordinates, so highlighting
    /// still covers the visible text and nothing is deleted from the book.
    ///
    /// Mapping rules: a sentence *starting* at a marker boundary starts after
    /// the marker (markers between sentences belong to neither); a sentence
    /// *ending* at a marker boundary ends before it. Markers strictly inside
    /// a sentence stay inside its display range.
    public func segment(_ text: String, excludingUTF16Ranges markers: [NSRange]) -> [Sentence] {
        let valid = markers
            .filter { $0.length > 0 && $0.location >= 0 && $0.location + $0.length <= (text as NSString).length }
            .sorted { $0.location < $1.location }
        guard !valid.isEmpty else { return segment(text) }

        // Linguistic copy with markers removed.
        let nsText = NSMutableString(string: text)
        for marker in valid.reversed() {
            nsText.replaceCharacters(in: marker, with: "")
        }
        let linguistic = nsText as String

        // Map a linguistic UTF-16 offset back to a display offset.
        // `isEnd` controls the boundary rule at exact marker positions.
        func displayOffset(_ linguisticOffset: Int, isEnd: Bool) -> Int {
            var display = linguisticOffset
            for marker in valid {
                if isEnd ? (display > marker.location) : (display >= marker.location) {
                    display += marker.length
                } else {
                    break
                }
            }
            return display
        }

        let displayNS = text as NSString
        let whitespace = CharacterSet.whitespacesAndNewlines
        return segment(linguistic).compactMap { sentence in
            var start = displayOffset(sentence.range.location, isEnd: false)
            var end = displayOffset(sentence.range.location + sentence.range.length, isEnd: true)
            guard end > start, end <= displayNS.length else { return nil }
            // Tighten whitespace edges so highlights stay snug.
            while start < end, let scalar = Unicode.Scalar(displayNS.character(at: start)), whitespace.contains(scalar) {
                start += 1
            }
            while end > start, let scalar = Unicode.Scalar(displayNS.character(at: end - 1)), whitespace.contains(scalar) {
                end -= 1
            }
            guard end > start else { return nil }
            let range = NSRange(location: start, length: end - start)
            return Sentence(text: displayNS.substring(with: range), range: range)
        }
    }

    /// Splits `text` into sentences with UTF-16 ranges into `text`.
    public func segment(_ text: String) -> [Sentence] {
        guard !text.isEmpty else { return [] }

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var raw: [Range<String.Index>] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            raw.append(range)
            return true
        }
        if raw.isEmpty {
            raw = [text.startIndex..<text.endIndex]
        }

        // Merge pass: rejoin fragments that are not real sentence boundaries.
        var merged: [Range<String.Index>] = []
        for range in raw {
            if let last = merged.last, shouldMerge(text: text, first: last, second: range) {
                merged[merged.count - 1] = last.lowerBound..<range.upperBound
            } else {
                merged.append(range)
            }
        }

        return merged.compactMap { range in
            let sentenceText = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sentenceText.isEmpty else { return nil }
            // Trim the NSRange to the non-whitespace core so highlights are tight.
            var trimmed = range
            while trimmed.lowerBound < trimmed.upperBound, text[trimmed.lowerBound].isWhitespace {
                trimmed = text.index(after: trimmed.lowerBound)..<trimmed.upperBound
            }
            while trimmed.lowerBound < trimmed.upperBound, text[text.index(before: trimmed.upperBound)].isWhitespace {
                trimmed = trimmed.lowerBound..<text.index(before: trimmed.upperBound)
            }
            return Sentence(text: sentenceText, range: NSRange(trimmed, in: text))
        }
    }

    /// True when `first` obviously ends mid-sentence and `second` continues it.
    private func shouldMerge(text: String, first: Range<String.Index>, second: Range<String.Index>) -> Bool {
        let head = String(text[first]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(text[second]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty, !tail.isEmpty else { return true }

        // Ends with a single-letter initial: "Mr. J." + "R. Tolkien left."
        if head.wholeMatch(of: /.*(?:^|[\s(“"'])[A-Z]\.$/.dotMatchesNewlines()) != nil {
            return true
        }
        // Ends with an abbreviation NLTokenizer sometimes misses.
        let abbreviations = ["vs.", "etc.", "e.g.", "i.e.", "cf.", "No.", "no.", "St.", "Fig.", "fig.", "Eq.", "pp.", "p.", "Vol.", "vol.", "Ch.", "ch."]
        if abbreviations.contains(where: { head.hasSuffix(" " + $0) || head == $0 }),
           let firstChar = tail.first, firstChar.isLowercase || firstChar.isNumber {
            return true
        }
        // No terminal punctuation at all and the next fragment starts lowercase.
        if let lastChar = head.last, !"!?.:;…\"'”’)".contains(lastChar),
           let firstChar = tail.first, firstChar.isLowercase {
            return true
        }
        return false
    }
}
