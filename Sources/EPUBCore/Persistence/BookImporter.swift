import Foundation

/// Imports an EPUB: copies it into the managed library, extracts metadata and
/// the cover, and produces a `BookRecord`. The user's original file is never
/// modified or deleted.
public struct BookImporter: Sendable {
    public init() {}

    public func importBook(from sourceURL: URL) throws -> BookRecord {
        AppPaths.ensureDirectoriesExist()

        guard sourceURL.pathExtension.lowercased() == "epub" else {
            throw EPUBError.notAnEPUB(sourceURL.pathExtension)
        }

        let id = UUID()
        let storedFileName = id.uuidString + ".epub"
        let storedURL = AppPaths.books.appending(path: storedFileName)
        try FileManager.default.copyItem(at: sourceURL, to: storedURL)

        do {
            let archive = try EPUBArchive(
                epubURL: storedURL,
                destination: AppPaths.extracted.appending(path: id.uuidString)
            )
            let metadata = try EPUBParser().parseMetadata(from: archive)

            var coverFileName: String?
            if let coverPath = metadata.coverImagePath,
               let coverData = archive.data(forArchivePath: coverPath) {
                let ext = (coverPath as NSString).pathExtension.isEmpty ? "img" : (coverPath as NSString).pathExtension
                let name = id.uuidString + "." + ext
                try? coverData.write(to: AppPaths.covers.appending(path: name), options: .atomic)
                coverFileName = name
            }

            let fallbackTitle = sourceURL.deletingPathExtension().lastPathComponent
            return BookRecord(
                id: id,
                title: metadata.title ?? fallbackTitle,
                author: metadata.author ?? "Unknown Author",
                metadata: metadata,
                storedFileName: storedFileName,
                originalPath: sourceURL.path,
                coverFileName: coverFileName
            )
        } catch {
            // Leave nothing half-imported behind.
            try? FileManager.default.removeItem(at: storedURL)
            try? FileManager.default.removeItem(at: AppPaths.extracted.appending(path: id.uuidString))
            throw error
        }
    }

    /// The library book whose managed copy is byte-identical to `sourceURL`,
    /// so opening the same file again resumes it instead of duplicating it.
    /// Prefers the most recently opened match.
    public func existingRecord(
        matching sourceURL: URL,
        in records: [BookRecord],
        booksDirectory: URL = AppPaths.books
    ) -> BookRecord? {
        records
            .filter {
                FileManager.default.contentsEqual(
                    atPath: sourceURL.path,
                    andPath: booksDirectory.appending(path: $0.storedFileName).path
                )
            }
            .max { ($0.lastOpenedDate ?? .distantPast) < ($1.lastOpenedDate ?? .distantPast) }
    }

    /// Removes the managed copies for a record. Never touches the original file.
    public func removeManagedFiles(for record: BookRecord) {
        try? FileManager.default.removeItem(at: record.storedURL)
        try? FileManager.default.removeItem(at: record.extractionURL)
        if let coverURL = record.coverURL {
            try? FileManager.default.removeItem(at: coverURL)
        }
    }

    /// Opens (parses) a book for reading.
    public func openBook(_ record: BookRecord) throws -> ParsedBook {
        guard FileManager.default.fileExists(atPath: record.storedURL.path) else {
            throw EPUBError.fileMissing(record.storedURL.path)
        }
        let archive = try EPUBArchive(epubURL: record.storedURL, destination: record.extractionURL)
        return try EPUBParser().parseBook(from: archive)
    }
}
