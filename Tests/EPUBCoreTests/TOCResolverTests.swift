import Foundation
import Testing
@testable import EPUBCore

@Suite struct TOCResolverTests {
    /// An omnibus-style book: spine doc 0 holds three TOC chapters at blocks
    /// 0/10/20; spine doc 1 is a file-level chapter with no fragment.
    private func makeBook() -> ParsedBook {
        func block(_ anchor: String? = nil) -> Block {
            var b = Block(kind: .paragraph, text: "Some sentence.")
            b.sentences = [Sentence(text: "Some sentence.", range: NSRange(location: 0, length: 14))]
            if let anchor { b.anchorIDs = [anchor] }
            return b
        }
        var blocks0: [Block] = []
        for i in 0..<30 {
            switch i {
            case 0: blocks0.append(block("ch1"))
            case 10: blocks0.append(block("ch2"))
            case 20: blocks0.append(block("ch3"))
            default: blocks0.append(block())
            }
        }
        let chapters = [
            Chapter(index: 0, href: "omnibus.xhtml", title: "CHAPTER 1. First.", blocks: blocks0),
            Chapter(index: 1, href: "last.xhtml", title: "Standalone", blocks: [block()]),
        ]
        let toc = [
            TOCEntry(id: 0, title: "Chapter One", chapterIndex: 0, fragment: "ch1", depth: 0),
            TOCEntry(id: 1, title: "Chapter Two", chapterIndex: 0, fragment: "ch2", depth: 0),
            TOCEntry(id: 2, title: "Chapter Three", chapterIndex: 0, fragment: "ch3", depth: 0),
            TOCEntry(id: 3, title: "Standalone", chapterIndex: 1, fragment: nil, depth: 0),
            TOCEntry(id: 4, title: "Ghost", chapterIndex: 0, fragment: "missing-anchor", depth: 0),
        ]
        return ParsedBook(
            metadata: EPUBMetadata(), chapters: chapters, tableOfContents: toc,
            resourceRoot: URL(filePath: "/tmp")
        )
    }

    private func pos(_ c: Int, _ b: Int) -> TextPosition {
        TextPosition(chapterIndex: c, blockIndex: b, sentenceIndex: 0)
    }

    @Test func resolvesNearestPrecedingEntryWithinOmnibusFile() {
        let resolver = TOCResolver(book: makeBook())
        #expect(resolver.entry(for: pos(0, 0))?.title == "Chapter One")
        #expect(resolver.entry(for: pos(0, 9))?.title == "Chapter One")
        #expect(resolver.entry(for: pos(0, 10))?.title == "Chapter Two")
        #expect(resolver.entry(for: pos(0, 19))?.title == "Chapter Two")
        #expect(resolver.entry(for: pos(0, 20))?.title == "Chapter Three")
        #expect(resolver.entry(for: pos(0, 29))?.title == "Chapter Three")
    }

    @Test func fileLevelEntryAndCrossChapterCarry() {
        let resolver = TOCResolver(book: makeBook())
        #expect(resolver.entry(for: pos(1, 0))?.title == "Standalone")
    }

    @Test func unresolvableAnchorsAreSkippedNotMislabeled() {
        let resolver = TOCResolver(book: makeBook())
        // "Ghost" points at a missing anchor; it must never win.
        for b in 0..<30 {
            #expect(resolver.entry(for: pos(0, b))?.title != "Ghost")
        }
    }

    @Test func titleFallsBackToSpineChapterTitle() {
        var book = makeBook()
        book.tableOfContents = []
        let resolver = TOCResolver(book: book)
        #expect(resolver.entry(for: pos(0, 5)) == nil)
        #expect(resolver.title(for: pos(0, 5), in: book) == "CHAPTER 1. First.")
    }
}
