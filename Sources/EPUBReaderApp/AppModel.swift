import Foundation
import EPUBCore
import Observation

/// Library state, global pronunciation rules, bookmarks, and book opening.
@Observable
final class AppModel {
    private(set) var books: [BookRecord] = []
    private(set) var globalPronunciations: [PronunciationRule] = []
    private(set) var bookmarks: [Bookmark] = []

    /// The currently open book, if any.
    var openBook: OpenBook?

    /// The book currently being parsed/opened; drives the library's loading
    /// state and blocks duplicate open requests.
    private(set) var openingBookID: UUID?

    /// Files handed over by macOS (Finder "Open With", double-click, Dock
    /// drop) that are waiting to be imported and opened.
    private var incomingFiles: [URL] = []
    private var isProcessingIncomingFiles = false

    /// A user-visible, non-fatal notice (import errors, voice fallback, …).
    var notice: String?

    private let importer = BookImporter()

    init() {
        AppPaths.ensureDirectoriesExist()
        books = JSONStore.load([BookRecord].self, from: AppPaths.libraryFile) ?? []
        globalPronunciations = JSONStore.load([PronunciationRule].self, from: AppPaths.pronunciationsFile) ?? []
        bookmarks = JSONStore.load([Bookmark].self, from: AppPaths.bookmarksFile) ?? []
    }

    // MARK: - Import / remove

    func importBooks(from urls: [URL]) {
        var failures: [String] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let record = try importer.importBook(from: url)
                books.append(record)
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        saveLibrary()
        if !failures.isEmpty {
            notice = failures.joined(separator: "\n")
        }
    }

    /// Removes the library entry and the app's managed copies.
    /// The user's original file is never touched.
    func removeBook(_ record: BookRecord) {
        importer.removeManagedFiles(for: record)
        books.removeAll { $0.id == record.id }
        bookmarks.removeAll { $0.bookID == record.id }
        saveLibrary()
        saveBookmarks()
    }

    // MARK: - Open / close

    /// Opens a book. Parsing runs off the main thread; `openingBookID` is set
    /// synchronously so the UI can acknowledge the click immediately, and it
    /// guards against duplicate open requests while one is in flight.
    func open(_ record: BookRecord) async {
        guard openingBookID == nil, openBook == nil else { return }
        openingBookID = record.id
        defer { openingBookID = nil }
        do {
            let parsed = try await Task.detached(priority: .userInitiated) {
                try BookImporter().openBook(record)
            }.value
            var updated = record
            updated.lastOpenedDate = .now
            update(record: updated)
            openBook = OpenBook(record: updated, parsed: parsed)
        } catch {
            notice = error.localizedDescription
        }
    }

    func closeBook() {
        openBook = nil
    }

    /// Opens EPUBs handed over by macOS, importing any the library doesn't
    /// already have. Every file is imported; the last one replaces the book
    /// being read. Requests arriving mid-import are queued.
    func openFiles(_ urls: [URL]) async {
        incomingFiles += urls
        guard !isProcessingIncomingFiles else { return }
        isProcessingIncomingFiles = true
        defer { isProcessingIncomingFiles = false }

        while !incomingFiles.isEmpty {
            var bookToShow: UUID?
            var failures: [String] = []
            while !incomingFiles.isEmpty {
                do {
                    bookToShow = try await libraryBook(for: incomingFiles.removeFirst())
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            if !failures.isEmpty {
                notice = failures.joined(separator: "\n")
            }
            // A book clicked in the library may still be loading.
            while openingBookID != nil {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if let bookToShow, openBook?.record.id != bookToShow {
                closeBook()
                if let record = books.first(where: { $0.id == bookToShow }) {
                    await open(record)
                }
            }
        }
    }

    private func libraryBook(for url: URL) async throws -> UUID {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let known = books
        let (record, isNew) = try await Task.detached(priority: .userInitiated) {
            let importer = BookImporter()
            if let existing = importer.existingRecord(matching: url, in: known) {
                return (existing, false)
            }
            return (try importer.importBook(from: url), true)
        }.value
        if isNew {
            books.append(record)
            saveLibrary()
        }
        return record.id
    }

    // MARK: - Record updates

    func update(record: BookRecord) {
        if let index = books.firstIndex(where: { $0.id == record.id }) {
            books[index] = record
            saveLibrary()
        }
    }

    /// Persists the semantic cursor plus progress under both scopes, so the
    /// library can display either without reparsing the book.
    func savePosition(_ position: TextPosition, progressEntire: Double, progressMain: Double, for bookID: UUID) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].position = position
        books[index].progress = progressEntire
        books[index].progressMainOnly = progressMain
        saveLibrary()
    }

    // MARK: - Pronunciations

    func addGlobalPronunciation(_ rule: PronunciationRule) {
        globalPronunciations.append(rule)
        savePronunciations()
    }

    func updateGlobalPronunciation(_ rule: PronunciationRule) {
        if let index = globalPronunciations.firstIndex(where: { $0.id == rule.id }) {
            globalPronunciations[index] = rule
            savePronunciations()
        }
    }

    func removeGlobalPronunciations(at offsets: IndexSet) {
        globalPronunciations.remove(atOffsets: offsets)
        savePronunciations()
    }

    func addBookPronunciation(_ rule: PronunciationRule, bookID: UUID) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].pronunciationRules.append(rule)
        saveLibrary()
        refreshOpenBookRecord()
    }

    func removeBookPronunciation(_ rule: PronunciationRule, bookID: UUID) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].pronunciationRules.removeAll { $0.id == rule.id }
        saveLibrary()
        refreshOpenBookRecord()
    }

    /// Effective rules for a book: per-book overrides global on the same term.
    func effectiveRules(for record: BookRecord) -> [PronunciationRule] {
        let bookWritten = Set(record.pronunciationRules.map { $0.written.lowercased() })
        let globals = globalPronunciations.filter { !bookWritten.contains($0.written.lowercased()) }
        return record.pronunciationRules + globals
    }

    private func refreshOpenBookRecord() {
        if let open = openBook, let updated = books.first(where: { $0.id == open.record.id }) {
            openBook?.record = updated
        }
    }

    // MARK: - Bookmarks

    func addBookmark(_ bookmark: Bookmark) {
        bookmarks.append(bookmark)
        saveBookmarks()
    }

    func removeBookmark(_ bookmark: Bookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        saveBookmarks()
    }

    func bookmarks(for bookID: UUID) -> [Bookmark] {
        bookmarks.filter { $0.bookID == bookID }.sorted { $0.createdDate > $1.createdDate }
    }

    // MARK: - Persistence

    private func saveLibrary() {
        try? JSONStore.save(books, to: AppPaths.libraryFile)
    }

    private func savePronunciations() {
        try? JSONStore.save(globalPronunciations, to: AppPaths.pronunciationsFile)
    }

    private func saveBookmarks() {
        try? JSONStore.save(bookmarks, to: AppPaths.bookmarksFile)
    }
}

/// A book that is currently open in the reader.
@Observable
final class OpenBook {
    var record: BookRecord
    let parsed: ParsedBook

    init(record: BookRecord, parsed: ParsedBook) {
        self.record = record
        self.parsed = parsed
    }
}
