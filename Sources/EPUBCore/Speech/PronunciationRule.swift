import Foundation

/// One user-defined pronunciation correction: whenever `written` appears as a
/// whole word (or word sequence), speak `spoken` instead. Affects speech only.
public struct PronunciationRule: Sendable, Codable, Identifiable, Equatable {
    public var id: UUID
    public var written: String
    public var spoken: String
    /// When true, matching is case-sensitive. Default false.
    public var caseSensitive: Bool

    public init(id: UUID = UUID(), written: String, spoken: String, caseSensitive: Bool = false) {
        self.id = id
        self.written = written
        self.spoken = spoken
        self.caseSensitive = caseSensitive
    }
}

public enum PronunciationApplier {
    /// Applies rules to `text` with whole-word boundaries; longer written forms
    /// win over shorter ones so "New York City" beats "New York".
    public static func apply(_ rules: [PronunciationRule], to text: String) -> String {
        guard !rules.isEmpty, !text.isEmpty else { return text }
        var result = text
        let ordered = rules
            .filter { !$0.written.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.written.count > $1.written.count }
        for rule in ordered {
            let escaped = NSRegularExpression.escapedPattern(for: rule.written)
            // \b only works at word characters; fall back to lookarounds so
            // punctuation-adjacent terms (e.g. "C++") still match whole tokens.
            let pattern = "(?<![\\w])\(escaped)(?![\\w])"
            var options: NSRegularExpression.Options = []
            if !rule.caseSensitive { options.insert(.caseInsensitive) }
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { continue }
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: NSRegularExpression.escapedTemplate(for: rule.spoken)
            )
        }
        return result
    }
}
