import Foundation
import Testing
@testable import EPUBCore

/// Opening a file from Finder must resume a book already in the library
/// rather than importing a duplicate.
@Suite struct ExistingRecordTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "ExistingRecord-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func write(_ contents: String, as name: String) throws -> URL {
        let url = directory.appending(path: name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    @Test func matchesByContentsRegardlessOfNameOrLocation() throws {
        _ = try write("book A", as: "a.epub")
        _ = try write("book B", as: "b.epub")
        let opened = try write("book B", as: "Renamed Download.epub")
        let records = [
            BookRecord(title: "A", author: "", storedFileName: "a.epub"),
            BookRecord(title: "B", author: "", storedFileName: "b.epub"),
        ]
        let match = BookImporter().existingRecord(matching: opened, in: records, booksDirectory: directory)
        #expect(match?.title == "B")
    }

    @Test func differentContentsOrMissingCopyDoNotMatch() throws {
        _ = try write("edition 1", as: "a.epub")
        let opened = try write("edition 2", as: "new.epub")
        let records = [
            BookRecord(title: "Old edition", author: "", storedFileName: "a.epub"),
            BookRecord(title: "Copy missing", author: "", storedFileName: "gone.epub"),
        ]
        #expect(BookImporter().existingRecord(matching: opened, in: records, booksDirectory: directory) == nil)
    }

    @Test func prefersMostRecentlyOpenedDuplicate() throws {
        _ = try write("same", as: "a.epub")
        _ = try write("same", as: "b.epub")
        let opened = try write("same", as: "new.epub")
        let records = [
            BookRecord(title: "Never opened", author: "", storedFileName: "a.epub"),
            BookRecord(title: "In progress", author: "", storedFileName: "b.epub", lastOpenedDate: .now),
        ]
        let match = BookImporter().existingRecord(matching: opened, in: records, booksDirectory: directory)
        #expect(match?.title == "In progress")
    }
}
