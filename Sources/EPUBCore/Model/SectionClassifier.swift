import Foundation

/// Structural role of a spine section, for progress calculation.
/// The UI consumes this classification; it never inspects headings itself.
public enum SectionRole: Sendable, Equatable {
    case frontMatter
    case mainContent
    case backMatter(BackMatterKind)
    /// Not confidently classifiable — treated as main content everywhere
    /// (conservative: never silently exclude a real chapter).
    case unknown

    /// Whether this section counts toward "Main Content Only" progress.
    public var countsAsMainContent: Bool {
        switch self {
        case .mainContent, .unknown: true
        case .frontMatter, .backMatter: false
        }
    }
}

public enum BackMatterKind: Sendable, Equatable {
    case appendix
    case notes
    case references
    case bibliography
    case index
    case glossary
    case acknowledgments
    case other
}

/// Conservative semantic classification of spine sections.
///
/// Priority order:
/// 1. **EPUB semantics** (`epub:type` on the document body / top sections):
///    bodymatter/chapter/part → main; backmatter kinds → back matter;
///    decorative front-matter types → front matter. Foreword, preface,
///    introduction, prologue, and epilogue count as *main* reading content.
/// 2. **Title heuristics**, matching the section's *title* only — never its
///    prose — with exact/prefix patterns ("Notes" is back matter; "Notes on
///    the Experiment" is not).
/// 3. Otherwise `.unknown` (counts as main).
///
/// Position awareness: acknowledgments/aftermatter titles only classify as
/// back matter in the final third of the spine, and front-matter titles only
/// in the first third — a mid-book "Copyright" heading stays main.
public enum SectionClassifier {
    // MARK: - epub:type vocabularies (EPUB Structural Semantics)

    private static let mainTypes: Set<String> = [
        "bodymatter", "chapter", "part", "volume", "prologue", "epilogue",
        "conclusion", "preamble", "introduction", "preface", "foreword",
    ]

    private static let backTypes: [String: BackMatterKind] = [
        "backmatter": .other,
        "appendix": .appendix,
        "endnotes": .notes,
        "footnotes": .notes,
        "rearnotes": .notes,
        "bibliography": .bibliography,
        "index": .index,
        "glossary": .glossary,
        "acknowledgments": .acknowledgments,
        "afterword": .other,
        "colophon": .other,
    ]

    private static let frontTypes: Set<String> = [
        "frontmatter", "cover", "covertitle", "titlepage", "halftitlepage",
        "copyright-page", "imprint", "dedication", "epigraph", "toc",
        "landmarks", "loi", "lot",
    ]

    // MARK: - Title vocabularies (exact match after normalization)

    private static let backTitles: [String: BackMatterKind] = [
        "notes": .notes, "endnotes": .notes, "footnotes": .notes,
        "references": .references, "reference list": .references,
        "bibliography": .bibliography, "works cited": .bibliography,
        "literature cited": .bibliography, "sources cited": .bibliography,
        "index": .index, "indexes": .index, "indices": .index,
        "glossary": .glossary,
        "appendix": .appendix, "appendices": .appendix, "appendixes": .appendix,
    ]

    private static let lateOnlyBackTitles: [String: BackMatterKind] = [
        "acknowledgments": .acknowledgments, "acknowledgements": .acknowledgments,
        "about the author": .other, "about the authors": .other,
        "also by the author": .other, "afterword": .other, "colophon": .other,
    ]

    private static let earlyOnlyFrontTitles: Set<String> = [
        "cover", "title page", "half title", "half title page", "copyright",
        "copyright page", "contents", "table of contents", "dedication",
        "epigraph", "praise", "frontispiece", "list of illustrations",
        "list of tables", "imprint",
    ]

    /// Classifies one section.
    /// - semanticTypes: space-separated `epub:type` tokens from the document.
    /// - title: the section's display title (from TOC or first heading).
    /// - spineFraction: section position within the spine, 0.0–1.0.
    public static func classify(
        semanticTypes: [String],
        title: String,
        spineFraction: Double
    ) -> SectionRole {
        // 1. EPUB semantics take precedence.
        let types = Set(semanticTypes.flatMap { $0.split(separator: " ").map { $0.lowercased() } })
        if let backKind = types.compactMap({ backTypes[$0] }).first {
            return .backMatter(backKind)
        }
        if !types.isDisjoint(with: mainTypes) {
            return .mainContent
        }
        if !types.isDisjoint(with: frontTypes) {
            return .frontMatter
        }

        // 2. Title heuristics (exact/prefix matches only — never prose).
        let normalized = normalize(title)
        if let kind = backTitles[normalized] {
            return .backMatter(kind)
        }
        // "Appendix A", "Appendix 1: Data", "APPENDIX: Title" style prefixes —
        // "appendix" followed by a non-letter, so "appendixes of the mind"
        // never matches as a title but real appendix headings do.
        if normalized.hasPrefix("appendix"),
           normalized.count > "appendix".count,
           let next = normalized.dropFirst("appendix".count).first,
           !next.isLetter {
            return .backMatter(.appendix)
        }
        if spineFraction > 0.66, let kind = lateOnlyBackTitles[normalized] {
            return .backMatter(kind)
        }
        if spineFraction < 0.34, earlyOnlyFrontTitles.contains(normalized) {
            return .frontMatter
        }

        return .unknown
    }

    private static func normalize(_ title: String) -> String {
        title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ".:;"))
    }
}
