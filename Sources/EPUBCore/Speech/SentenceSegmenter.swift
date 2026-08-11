import Foundation
import NaturalLanguage

/// Linguistic sentence segmentation built on NLTokenizer, with a merge pass for
/// the cases NLTokenizer gets wrong (single-letter initials like "J. R. Tolkien").
public struct SentenceSegmenter: Sendable {
    public init() {}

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
