import Foundation

/// Parses EPUB structure: container → package document (OPF) → spine, metadata,
/// navigation. Tolerant of imperfect EPUBs; throws only when the book is unusable.
public struct EPUBParser: Sendable {
    public init() {}

    /// Parses the whole book from an extracted archive.
    public func parseBook(from archive: EPUBArchive) throws -> ParsedBook {
        let package = try parsePackage(from: archive)
        let contentParser = ChapterContentParser()

        let toc = NavParser().parseTOC(package: package, archive: archive)

        var chapters: [Chapter] = []
        chapters.reserveCapacity(package.spineHrefs.count)
        for (index, href) in package.spineHrefs.enumerated() {
            let url = archive.url(forArchivePath: href)
            let content = (try? contentParser.parseContent(fileURL: url, archiveHref: href)) ?? (blocks: [], semanticTypes: [])
            var blocks = content.blocks
            ReferenceSectionDetector.markReferenceSections(in: &blocks)
            let title = chapterTitle(for: href, index: index, toc: toc, blocks: blocks)
            chapters.append(Chapter(
                index: index, href: href, title: title, blocks: blocks,
                semanticTypes: content.semanticTypes
            ))
        }

        guard !chapters.isEmpty else { throw EPUBError.emptySpine }

        // Structural roles for progress calculation (front/main/back matter).
        let spineCount = Double(max(chapters.count - 1, 1))
        for i in chapters.indices {
            chapters[i].role = SectionClassifier.classify(
                semanticTypes: chapters[i].semanticTypes,
                title: chapters[i].title,
                spineFraction: Double(i) / spineCount
            )
        }

        // Resolve TOC targets to chapter indices now that spine order is known.
        let hrefToIndex = Dictionary(chapters.map { (normalize($0.href), $0.index) }, uniquingKeysWith: { first, _ in first })
        let resolvedTOC = toc.map { raw in
            var entry = raw.entry
            entry.chapterIndex = raw.rawHref.flatMap { hrefToIndex[normalize($0)] }
            return entry
        }

        return ParsedBook(
            metadata: package.metadata,
            chapters: chapters,
            tableOfContents: resolvedTOC,
            resourceRoot: archive.extractedRoot
        )
    }

    /// Parses only the metadata (for import/library display).
    public func parseMetadata(from archive: EPUBArchive) throws -> EPUBMetadata {
        try parsePackage(from: archive).metadata
    }

    // MARK: - Package document

    struct PackageInfo: Sendable {
        var metadata = EPUBMetadata()
        /// Spine document hrefs relative to the archive root, in reading order.
        var spineHrefs: [String] = []
        /// href (archive-relative) of the EPUB 3 nav document, if declared.
        var navHref: String?
        /// href (archive-relative) of the EPUB 2 NCX, if declared.
        var ncxHref: String?
        /// Directory of the OPF, relative to archive root ("" or "OEBPS/" style).
        var opfDirectory: String = ""
    }

    func parsePackage(from archive: EPUBArchive) throws -> PackageInfo {
        guard let containerData = archive.data(forArchivePath: "META-INF/container.xml"),
              let containerDoc = try? XMLDocument(data: containerData),
              let rootfile = (try? containerDoc.nodes(forXPath: "//*[local-name()='rootfile']/@full-path"))?.first?.stringValue,
              !rootfile.isEmpty
        else {
            throw EPUBError.missingContainer
        }

        guard let opfData = archive.data(forArchivePath: rootfile),
              let opf = try? XMLDocument(data: opfData)
        else {
            throw EPUBError.missingPackageDocument(rootfile)
        }

        var info = PackageInfo()
        info.opfDirectory = (rootfile as NSString).deletingLastPathComponent
        let base = info.opfDirectory.isEmpty ? "" : info.opfDirectory + "/"

        // Metadata (Dublin Core)
        func dc(_ name: String) -> String? {
            let value = (try? opf.nodes(forXPath: "//*[local-name()='metadata']/*[local-name()='\(name)']"))?
                .first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (value?.isEmpty ?? true) ? nil : value
        }
        info.metadata.title = dc("title")
        info.metadata.author = dc("creator")
        info.metadata.publisher = dc("publisher")
        info.metadata.language = dc("language")
        info.metadata.identifier = dc("identifier")
        info.metadata.publicationDate = dc("date")
        info.metadata.bookDescription = dc("description")

        // Manifest: id → (href, mediaType, properties)
        struct ManifestItem { var href: String; var mediaType: String; var properties: String }
        var manifest: [String: ManifestItem] = [:]
        for node in (try? opf.nodes(forXPath: "//*[local-name()='manifest']/*[local-name()='item']")) ?? [] {
            guard let element = node as? XMLElement,
                  let id = element.attribute(forName: "id")?.stringValue,
                  let href = element.attribute(forName: "href")?.stringValue
            else { continue }
            manifest[id] = ManifestItem(
                href: base + href,
                mediaType: element.attribute(forName: "media-type")?.stringValue ?? "",
                properties: element.attribute(forName: "properties")?.stringValue ?? ""
            )
        }

        // Spine
        var ncxID: String?
        if let spine = (try? opf.nodes(forXPath: "//*[local-name()='spine']"))?.first as? XMLElement {
            ncxID = spine.attribute(forName: "toc")?.stringValue
        }
        for node in (try? opf.nodes(forXPath: "//*[local-name()='spine']/*[local-name()='itemref']")) ?? [] {
            guard let element = node as? XMLElement,
                  let idref = element.attribute(forName: "idref")?.stringValue,
                  let item = manifest[idref]
            else { continue }
            // Skip non-document spine entries (some EPUBs put images in the spine).
            if item.mediaType.contains("xhtml") || item.mediaType.contains("html") || item.mediaType.isEmpty {
                info.spineHrefs.append(item.href)
            }
        }

        // Navigation documents
        info.navHref = manifest.values.first { $0.properties.split(separator: " ").contains("nav") }?.href
        if let ncxID, let item = manifest[ncxID] {
            info.ncxHref = item.href
        } else {
            info.ncxHref = manifest.values.first { $0.mediaType == "application/x-dtbncx+xml" }?.href
        }

        // Cover image: properties="cover-image", then <meta name="cover">, then first image.
        var cover = manifest.values.first { $0.properties.split(separator: " ").contains("cover-image") }?.href
        if cover == nil,
           let coverID = (try? opf.nodes(forXPath: "//*[local-name()='meta'][@name='cover']/@content"))?.first?.stringValue,
           let item = manifest[coverID] {
            cover = item.href
        }
        if cover == nil {
            cover = manifest.values.first { $0.mediaType.hasPrefix("image/") }?.href
        }
        info.metadata.coverImagePath = cover

        guard !info.spineHrefs.isEmpty else { throw EPUBError.emptySpine }
        return info
    }

    // MARK: - Helpers

    private func chapterTitle(for href: String, index: Int, toc: [NavParser.RawTOCEntry], blocks: [Block]) -> String {
        if let entry = toc.first(where: { $0.rawHref.map(normalize) == normalize(href) && $0.entry.fragment == nil }) {
            return entry.entry.title
        }
        if let entry = toc.first(where: { $0.rawHref.map(normalize) == normalize(href) }) {
            return entry.entry.title
        }
        for block in blocks {
            if case .heading = block.kind, !block.text.isEmpty {
                return block.text
            }
        }
        return "Section \(index + 1)"
    }

    private func normalize(_ href: String) -> String {
        (href.removingPercentEncoding ?? href).lowercased()
    }
}

/// Marks blocks that belong to a References/Bibliography section, using heading
/// structure so ordinary prose containing the word "references" is never affected.
public enum ReferenceSectionDetector {
    static let referenceHeadings: Set<String> = [
        "references", "bibliography", "works cited", "literature cited",
        "reference list", "sources cited",
    ]

    public static func markReferenceSections(in blocks: inout [Block]) {
        var activeLevel: Int?
        for i in blocks.indices {
            if case .heading(let level) = blocks[i].kind {
                let title = blocks[i].text
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if let current = activeLevel, level <= current {
                    activeLevel = nil
                }
                if referenceHeadings.contains(title) {
                    activeLevel = level
                    blocks[i].isInReferenceSection = true
                    continue
                }
            }
            if activeLevel != nil {
                blocks[i].isInReferenceSection = true
            }
        }
    }
}
