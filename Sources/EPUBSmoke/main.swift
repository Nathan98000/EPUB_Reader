// epub-smoke: parse an EPUB with the app's real pipeline and print what the
// reader would see. Useful for corpus testing and debugging imperfect books.
//
//   swift run epub-smoke path/to/book.epub [--import]
//
// --import additionally imports the book into the app's local library, exactly
// as the Import button would.
import EPUBCore
import Foundation

let arguments = CommandLine.arguments.dropFirst()
guard let path = arguments.first(where: { !$0.hasPrefix("--") }) else {
    print("usage: epub-smoke <book.epub> [--import]")
    exit(1)
}
let shouldImport = arguments.contains("--import")
let epubURL = URL(filePath: path)

do {
    let tempDir = FileManager.default.temporaryDirectory.appending(path: "epub-smoke-\(UUID().uuidString)")
    let archive = try EPUBArchive(epubURL: epubURL, destination: tempDir)
    let book = try EPUBParser().parseBook(from: archive)

    print("Title:     \(book.metadata.title ?? "—")")
    print("Author:    \(book.metadata.author ?? "—")")
    print("Language:  \(book.metadata.language ?? "—")")
    print("Cover:     \(book.metadata.coverImagePath ?? "—")")
    print("Chapters:  \(book.chapters.count)")
    print("Sentences: \(book.totalSentenceCount)")
    print("TOC entries: \(book.tableOfContents.count)")

    // Fragment-anchor resolution: TOC entries that point inside a document
    // only navigate correctly if some block carries the target anchor id.
    var fragmentTotal = 0
    var fragmentResolved = 0
    var unresolvedSamples: [String] = []
    for entry in book.tableOfContents {
        guard let fragment = entry.fragment, let chapterIndex = entry.chapterIndex else { continue }
        fragmentTotal += 1
        let blocks = book.chapters[chapterIndex].blocks
        if blocks.contains(where: { $0.anchorIDs.contains(fragment) }) {
            fragmentResolved += 1
        } else if unresolvedSamples.count < 5 {
            unresolvedSamples.append("\(entry.title) → #\(fragment)")
        }
    }
    if fragmentTotal > 0 {
        print("TOC fragments resolved: \(fragmentResolved)/\(fragmentTotal)")
        for sample in unresolvedSamples {
            print("  unresolved: \(sample)")
        }
    }
    print()

    for chapter in book.chapters {
        let role = switch chapter.role {
        case .frontMatter: "front"
        case .mainContent: "main"
        case .backMatter(let kind): "back(\(kind))"
        case .unknown: "unknown→main"
        }
        print("— [\(chapter.index)] \(chapter.title)  (\(chapter.blocks.count) blocks, \(chapter.sentenceCount) sentences, \(role))")
        var kindCounts: [String: Int] = [:]
        for block in chapter.blocks {
            let key: String
            switch block.kind {
            case .heading(let level): key = "h\(level)"
            case .paragraph: key = "paragraph"
            case .blockquote: key = "blockquote"
            case .listItem: key = "listItem"
            case .table: key = "table"
            case .imageCaption: key = "caption"
            case .footnote: key = "footnote"
            case .image: key = "image"
            }
            kindCounts[key, default: 0] += 1
        }
        let summary = kindCounts.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: ", ")
        print("      \(summary)")
        let refs = blocksInReferences(chapter)
        if refs > 0 { print("      reference-section blocks: \(refs)") }
    }

    // Show the speech pipeline output for the first few sentences.
    var skip = SkipSettings()
    skip.skipCitations = true
    skip.skipFootnotes = true
    let preprocessor = SpeechPreprocessor()
    print("\nFirst spoken sentences (citations/footnotes skipped):")
    var shown = 0
    outer: for chapter in book.chapters {
        for block in chapter.blocks where !preprocessor.shouldSkipBlock(block, settings: skip) {
            for sentence in block.sentences {
                if let speech = preprocessor.speechText(for: sentence, in: block, settings: skip, pronunciationRules: []) {
                    print("  • \(speech)")
                    shown += 1
                    if shown >= 8 { break outer }
                }
            }
        }
    }

    try? FileManager.default.removeItem(at: tempDir)

    if shouldImport {
        let record = try BookImporter().importBook(from: epubURL)
        var library = JSONStore.load([BookRecord].self, from: AppPaths.libraryFile) ?? []
        library.append(record)
        try JSONStore.save(library, to: AppPaths.libraryFile)
        print("\nImported into library as \(record.id)")
    }
} catch {
    print("FAILED: \(error.localizedDescription)")
    exit(1)
}

func blocksInReferences(_ chapter: Chapter) -> Int {
    chapter.blocks.count(where: \.isInReferenceSection)
}
