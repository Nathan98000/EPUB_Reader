import Foundation
import Testing
@testable import EPUBCore

@Suite struct EPUBParsingTests {
    /// Extract + parse the fixture EPUB once per suite instance.
    let book: ParsedBook

    init() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "EPUBCoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let epubURL = try FixtureEPUB.write(to: dir)
        let archive = try EPUBArchive(epubURL: epubURL, destination: dir.appending(path: "extracted"))
        book = try EPUBParser().parseBook(from: archive)
    }

    @Test func metadataExtraction() {
        #expect(book.metadata.title == "Test Book")
        #expect(book.metadata.author == "Jane Author")
        #expect(book.metadata.language == "en")
        #expect(book.metadata.publisher == "Test Press")
        #expect(book.metadata.identifier == "urn:uuid:12345")
        #expect(book.metadata.coverImagePath == "OEBPS/images/cover.png")
    }

    @Test func spineOrderAndChapterTitles() {
        #expect(book.chapters.count == 2)
        #expect(book.chapters[0].href == "OEBPS/text/chapter1.xhtml")
        #expect(book.chapters[1].href == "OEBPS/text/chapter2.xhtml")
        #expect(book.chapters[0].title == "The Beginning")
        #expect(book.chapters[1].title == "The Middle")
    }

    @Test func tableOfContents() {
        #expect(book.tableOfContents.count == 3)
        #expect(book.tableOfContents[0].chapterIndex == 0)
        #expect(book.tableOfContents[1].chapterIndex == 1)
        #expect(book.tableOfContents[2].fragment == "second")
        #expect(book.tableOfContents[2].depth == 1)
    }

    @Test func blockClassification() throws {
        let blocks = book.chapters[0].blocks
        let kinds = blocks.map(\.kind)

        #expect(kinds.contains(.heading(level: 1)))
        #expect(kinds.contains(.paragraph))
        #expect(kinds.contains(.blockquote))
        #expect(kinds.contains(.listItem))
        #expect(kinds.contains(.imageCaption))
        #expect(kinds.contains(.table))
        #expect(kinds.contains(.footnote))
        #expect(kinds.contains(.image))

        let heading = try #require(blocks.first { $0.kind == .heading(level: 1) })
        #expect(heading.text == "The Beginning")

        let quote = try #require(blocks.first { $0.kind == .blockquote })
        #expect(quote.text == "To be, or not to be.")

        let table = try #require(blocks.first { $0.kind == .table })
        #expect(table.text.contains("Name, Age."))
        #expect(table.text.contains("Ada, 36."))

        let image = try #require(blocks.first { $0.kind == .image })
        #expect(image.imagePath == "OEBPS/images/pic.png")
        #expect(image.altText == "A picture")
    }

    @Test func footnoteMarkerRangeIsTracked() throws {
        let blocks = book.chapters[0].blocks
        let para = try #require(blocks.first { $0.text.contains("footnote marker") })
        #expect(para.noteMarkerRanges.count == 1)
        let range = para.noteMarkerRanges[0]
        let nsText = para.text as NSString
        #expect(nsText.substring(with: range) == "1")
    }

    @Test func sentenceSegmentationOnParsedBlocks() throws {
        let para = try #require(book.chapters[0].blocks.first { $0.text.contains("Dr. Smith") })
        #expect(para.sentences.count == 2)
        #expect(para.sentences[0].text == "Dr. Smith arrived at 3.5 minutes past noon.")
    }

    @Test func referenceSectionDetectedInChapter2() {
        let blocks = book.chapters[1].blocks
        let refEntries = blocks.filter(\.isInReferenceSection)
        #expect(refEntries.count == 3) // heading + two entries
        let prose = blocks.first { $0.text.contains("in passing") }
        #expect(prose?.isInReferenceSection == false)
    }

    @Test func anchorIDsForFragmentNavigation() {
        let blocks = book.chapters[1].blocks
        #expect(blocks.contains { $0.anchorIDs.contains("second") })
    }
}

@Suite struct MalformedEPUBTests {
    private func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "EPUBMalformed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func nonEpubExtensionIsRejected() throws {
        let dir = try makeDir()
        let url = dir.appending(path: "book.pdf")
        try Data("not an epub".utf8).write(to: url)
        #expect(throws: EPUBError.self) {
            _ = try EPUBArchive(epubURL: url, destination: dir.appending(path: "x"))
        }
    }

    @Test func corruptArchiveIsRejected() throws {
        let dir = try makeDir()
        let url = dir.appending(path: "book.epub")
        try Data("garbage bytes that are not a zip".utf8).write(to: url)
        #expect(throws: EPUBError.self) {
            _ = try EPUBArchive(epubURL: url, destination: dir.appending(path: "x"))
        }
    }

    @Test func missingFileIsRejected() throws {
        let dir = try makeDir()
        #expect(throws: EPUBError.self) {
            _ = try EPUBArchive(epubURL: dir.appending(path: "missing.epub"), destination: dir.appending(path: "x"))
        }
    }

    @Test func errorsHaveUserFacingDescriptions() {
        let errors: [EPUBError] = [
            .notAnEPUB("pdf"), .unreadableArchive, .missingContainer,
            .missingPackageDocument("x.opf"), .emptySpine, .fileMissing("/x"),
        ]
        for error in errors {
            #expect(!(error.errorDescription ?? "").isEmpty)
        }
    }
}

@Suite struct PersistenceTests {
    @Test func textPositionRoundTrip() throws {
        let position = TextPosition(
            chapterIndex: 3, blockIndex: 14, sentenceIndex: 2,
            chapterHref: "OEBPS/ch3.xhtml", sentencePrefix: "It was the best"
        )
        let data = try JSONEncoder().encode(position)
        let decoded = try JSONDecoder().decode(TextPosition.self, from: data)
        #expect(decoded == position)
    }

    @Test func bookRecordRoundTripThroughJSONStore() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "EPUBPersist-\(UUID().uuidString)")
        let file = dir.appending(path: "library.json")

        // Whole-second date: ISO 8601 round-trips at second precision.
        var record = BookRecord(
            title: "T", author: "A", storedFileName: "t.epub",
            addedDate: Date(timeIntervalSince1970: 1_700_000_000)
        )
        record.progress = 0.42
        record.position = TextPosition(chapterIndex: 1, blockIndex: 2, sentenceIndex: 3)
        record.pronunciationRules = [PronunciationRule(written: "a", spoken: "b")]

        try JSONStore.save([record], to: file)
        let loaded = JSONStore.load([BookRecord].self, from: file)
        #expect(loaded == [record])
    }

    @Test func loadFromMissingFileReturnsNil() {
        let missing = FileManager.default.temporaryDirectory.appending(path: "nope-\(UUID().uuidString).json")
        #expect(JSONStore.load([BookRecord].self, from: missing) == nil)
    }

    @Test func loadFromCorruptFileReturnsNil() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "corrupt-\(UUID().uuidString).json")
        try Data("{not json]]".utf8).write(to: file)
        #expect(JSONStore.load([BookRecord].self, from: file) == nil)
    }

    @Test func bookmarkRoundTrip() throws {
        let bookmark = Bookmark(
            bookID: UUID(),
            position: TextPosition(chapterIndex: 0, blockIndex: 1, sentenceIndex: 0),
            chapterTitle: "Ch 1",
            excerpt: "Some text",
            note: "interesting"
        )
        let data = try JSONEncoder().encode(bookmark)
        let decoded = try JSONDecoder().decode(Bookmark.self, from: data)
        #expect(decoded == bookmark)
    }
}
