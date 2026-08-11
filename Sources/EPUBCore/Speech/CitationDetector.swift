import Foundation

/// Conservative detection of in-text academic citations, for speech skipping.
/// Only removes text that confidently matches citation shapes; ordinary
/// parenthetical prose is left alone.
public struct CitationDetector: Sendable {
    public init() {}

    // (Smith, 2021) / (Smith & Jones, 2021) / (Smith et al., 2021)
    // (Smith, 2021, p. 14) / (Smith 2021; Jones 2022) / (see Smith, 2021)
    private nonisolated(unsafe) static let authorYear = try! NSRegularExpression(pattern:
        #"\((?:see |cf\. |e\.g\.,? )?\p{Lu}[\w’'\-]+(?:(?:,? (?:&|and) |, )\p{Lu}[\w’'\-]+)*(?:,? et al\.?)?,? \d{4}[a-z]?(?:, ?pp?\.? ?\d+(?:[-–]\d+)?)?(?:; ?[^();]{0,80}?\d{4}[a-z]?(?:, ?pp?\.? ?\d+(?:[-–]\d+)?)?)*\)"#
    )

    // [12] / [3–7] / [1, 4, 9] / [3-7,12]
    private nonisolated(unsafe) static let numericBracket = try! NSRegularExpression(pattern:
        #"\[\d{1,4}(?:\s?[-–]\s?\d{1,4})?(?:\s?,\s?\d{1,4}(?:\s?[-–]\s?\d{1,4})?)*\]"#
    )

    // Year-only parentheticals directly after a word: "Smith (2021) argued"
    private nonisolated(unsafe) static let bareYear = try! NSRegularExpression(pattern:
        #"(?<=[\w’'\-])\s\(\d{4}[a-z]?\)"#
    )

    /// UTF-16 ranges in `text` that are citations.
    public func citationRanges(in text: String) -> [NSRange] {
        let full = NSRange(text.startIndex..., in: text)
        var ranges: [NSRange] = []
        for regex in [Self.authorYear, Self.numericBracket, Self.bareYear] {
            for match in regex.matches(in: text, range: full) {
                ranges.append(match.range)
            }
        }
        return ranges.sorted { $0.location < $1.location }
    }
}
