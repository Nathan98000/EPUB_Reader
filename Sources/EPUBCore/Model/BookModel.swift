import Foundation

/// A fully parsed, in-memory representation of an EPUB book.
/// Value type; safe to pass across concurrency domains.
public struct ParsedBook: Sendable {
    public var metadata: EPUBMetadata
    public var chapters: [Chapter]
    public var tableOfContents: [TOCEntry]
    /// Root of the extracted archive on disk, for resolving image paths.
    public var resourceRoot: URL

    public init(metadata: EPUBMetadata, chapters: [Chapter], tableOfContents: [TOCEntry], resourceRoot: URL) {
        self.metadata = metadata
        self.chapters = chapters
        self.tableOfContents = tableOfContents
        self.resourceRoot = resourceRoot
    }

    public var totalSentenceCount: Int {
        chapters.reduce(0) { $0 + $1.sentenceCount }
    }
}

public struct EPUBMetadata: Sendable, Codable, Equatable {
    public var title: String?
    public var author: String?
    public var publisher: String?
    public var language: String?
    public var identifier: String?
    public var publicationDate: String?
    public var bookDescription: String?
    /// Path of the cover image inside the archive, relative to the archive root.
    public var coverImagePath: String?

    public init() {}
}

public struct Chapter: Sendable {
    /// Spine-relative index of this chapter.
    public var index: Int
    /// Href of the source document, relative to the archive root.
    public var href: String
    /// Best available display title (from TOC, first heading, or fallback).
    public var title: String
    public var blocks: [Block]
    /// `epub:type` tokens found on the document body / top-level sections.
    public var semanticTypes: [String]
    /// Structural role (front matter / main / back matter), for progress.
    public var role: SectionRole

    public init(
        index: Int,
        href: String,
        title: String,
        blocks: [Block],
        semanticTypes: [String] = [],
        role: SectionRole = .unknown
    ) {
        self.index = index
        self.href = href
        self.title = title
        self.blocks = blocks
        self.semanticTypes = semanticTypes
        self.role = role
    }

    public var sentenceCount: Int {
        blocks.reduce(0) { $0 + $1.sentences.count }
    }
}

public enum BlockKind: Sendable, Equatable {
    case heading(level: Int)
    case paragraph
    case blockquote
    case listItem
    case table
    case imageCaption
    case footnote
    case image
}

/// One block-level unit of readable content (a paragraph, heading, caption, …).
public struct Block: Sendable {
    public var kind: BlockKind
    /// Display text, derived from the EPUB. Never mutated by speech preprocessing.
    public var text: String
    /// Sentence subdivisions of `text`.
    public var sentences: [Sentence]
    /// UTF-16 ranges within `text` occupied by footnote/endnote reference markers
    /// (superscript numbers etc.). Excluded from speech when note skipping is on.
    public var noteMarkerRanges: [NSRange]
    /// For `.image` blocks: path of the image, relative to the archive root.
    public var imagePath: String?
    /// For `.image` blocks: alt text, if any (not spoken in v1).
    public var altText: String?
    /// Set by the reference-section post-pass: true when this block lives inside
    /// a References/Bibliography section.
    public var isInReferenceSection: Bool
    /// HTML `id` attributes seen on or in this block, for TOC-fragment targeting.
    public var anchorIDs: [String]

    public init(
        kind: BlockKind,
        text: String,
        sentences: [Sentence] = [],
        noteMarkerRanges: [NSRange] = [],
        imagePath: String? = nil,
        altText: String? = nil,
        isInReferenceSection: Bool = false,
        anchorIDs: [String] = []
    ) {
        self.kind = kind
        self.text = text
        self.sentences = sentences
        self.noteMarkerRanges = noteMarkerRanges
        self.imagePath = imagePath
        self.altText = altText
        self.isInReferenceSection = isInReferenceSection
        self.anchorIDs = anchorIDs
    }
}

/// One sentence within a block. `range` is a UTF-16 range into the block's text.
public struct Sentence: Sendable {
    public var text: String
    public var range: NSRange

    public init(text: String, range: NSRange) {
        self.text = text
        self.range = range
    }
}

/// A navigation entry from the EPUB's table of contents.
public struct TOCEntry: Sendable, Identifiable, Equatable {
    public var id: Int
    public var title: String
    /// Index into `ParsedBook.chapters`, or nil when the target isn't in the spine.
    public var chapterIndex: Int?
    /// Optional fragment identifier within the chapter document.
    public var fragment: String?
    /// Nesting depth, 0 for top-level entries.
    public var depth: Int

    public init(id: Int, title: String, chapterIndex: Int?, fragment: String?, depth: Int) {
        self.id = id
        self.title = title
        self.chapterIndex = chapterIndex
        self.fragment = fragment
        self.depth = depth
    }
}

/// A durable position within a book: semantic indices rather than pixels.
/// `chapterHref` and `sentencePrefix` allow best-effort recovery if indices
/// shift after a parser change. Equality and hashing use only the semantic
/// indices — two positions naming the same sentence are equal regardless of
/// which code path attached recovery metadata.
public struct TextPosition: Sendable, Codable, Equatable, Hashable, Comparable {
    public var chapterIndex: Int
    public var blockIndex: Int
    public var sentenceIndex: Int
    public var chapterHref: String?
    public var sentencePrefix: String?

    public static func == (lhs: TextPosition, rhs: TextPosition) -> Bool {
        lhs.chapterIndex == rhs.chapterIndex
            && lhs.blockIndex == rhs.blockIndex
            && lhs.sentenceIndex == rhs.sentenceIndex
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(chapterIndex)
        hasher.combine(blockIndex)
        hasher.combine(sentenceIndex)
    }

    /// Reading order over the semantic indices.
    public static func < (lhs: TextPosition, rhs: TextPosition) -> Bool {
        if lhs.chapterIndex != rhs.chapterIndex { return lhs.chapterIndex < rhs.chapterIndex }
        if lhs.blockIndex != rhs.blockIndex { return lhs.blockIndex < rhs.blockIndex }
        return lhs.sentenceIndex < rhs.sentenceIndex
    }

    public init(chapterIndex: Int, blockIndex: Int, sentenceIndex: Int, chapterHref: String? = nil, sentencePrefix: String? = nil) {
        self.chapterIndex = chapterIndex
        self.blockIndex = blockIndex
        self.sentenceIndex = sentenceIndex
        self.chapterHref = chapterHref
        self.sentencePrefix = sentencePrefix
    }

    public static let start = TextPosition(chapterIndex: 0, blockIndex: 0, sentenceIndex: 0)
}
