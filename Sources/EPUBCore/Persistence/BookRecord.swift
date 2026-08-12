import Foundation

/// One book in the library. The EPUB itself is copied into the app's managed
/// Books folder on import; `originalPath` remembers where it came from.
public struct BookRecord: Sendable, Codable, Identifiable, Equatable {
    public var id: UUID
    public var title: String
    public var author: String
    public var metadata: EPUBMetadata
    /// Filename of the managed copy inside AppPaths.books.
    public var storedFileName: String
    /// Where the user imported the file from (for "Reveal Original").
    public var originalPath: String?
    /// Filename of the cached cover inside AppPaths.covers, if any.
    public var coverFileName: String?
    public var addedDate: Date
    public var lastOpenedDate: Date?
    /// 0.0–1.0 fraction of sentences heard (entire-book scope).
    public var progress: Double
    /// Same position under the main-content-only scope; nil for records
    /// saved before this field existed (fall back to `progress`).
    public var progressMainOnly: Double?
    public var position: TextPosition?
    /// Per-book pronunciation rules (override globals on conflict).
    public var pronunciationRules: [PronunciationRule]

    public init(
        id: UUID = UUID(),
        title: String,
        author: String,
        metadata: EPUBMetadata = EPUBMetadata(),
        storedFileName: String,
        originalPath: String? = nil,
        coverFileName: String? = nil,
        addedDate: Date = .now,
        lastOpenedDate: Date? = nil,
        progress: Double = 0,
        progressMainOnly: Double? = nil,
        position: TextPosition? = nil,
        pronunciationRules: [PronunciationRule] = []
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.metadata = metadata
        self.storedFileName = storedFileName
        self.originalPath = originalPath
        self.coverFileName = coverFileName
        self.addedDate = addedDate
        self.lastOpenedDate = lastOpenedDate
        self.progress = progress
        self.progressMainOnly = progressMainOnly
        self.position = position
        self.pronunciationRules = pronunciationRules
    }

    public var storedURL: URL { AppPaths.books.appending(path: storedFileName) }
    public var coverURL: URL? { coverFileName.map { AppPaths.covers.appending(path: $0) } }
    public var extractionURL: URL { AppPaths.extracted.appending(path: id.uuidString) }
}

/// A user bookmark: durable semantic position plus an optional note.
public struct Bookmark: Sendable, Codable, Identifiable, Equatable {
    public var id: UUID
    public var bookID: UUID
    public var position: TextPosition
    public var chapterTitle: String
    public var excerpt: String
    public var note: String
    public var createdDate: Date

    public init(
        id: UUID = UUID(),
        bookID: UUID,
        position: TextPosition,
        chapterTitle: String,
        excerpt: String,
        note: String = "",
        createdDate: Date = .now
    ) {
        self.id = id
        self.bookID = bookID
        self.position = position
        self.chapterTitle = chapterTitle
        self.excerpt = excerpt
        self.note = note
        self.createdDate = createdDate
    }
}
