import Foundation

/// Parses the table of contents from an EPUB 3 nav document or EPUB 2 NCX.
public struct NavParser: Sendable {
    public init() {}

    /// A TOC entry plus the raw (archive-relative) href it pointed at, kept so
    /// the caller can resolve chapter indices against the spine.
    struct RawTOCEntry {
        var entry: TOCEntry
        var rawHref: String?
    }

    func parseTOC(package: EPUBParser.PackageInfo, archive: EPUBArchive) -> [RawTOCEntry] {
        if let navHref = package.navHref,
           let data = archive.data(forArchivePath: navHref) {
            let entries = parseNavDocument(data: data, navHref: navHref)
            if !entries.isEmpty { return entries }
        }
        if let ncxHref = package.ncxHref,
           let data = archive.data(forArchivePath: ncxHref) {
            return parseNCX(data: data, ncxHref: ncxHref)
        }
        return []
    }

    // MARK: - EPUB 3 nav document

    private func parseNavDocument(data: Data, navHref: String) -> [RawTOCEntry] {
        guard let doc = tidyXML(data) else { return [] }
        // Prefer the nav with epub:type="toc"; fall back to the first nav.
        let navs = (try? doc.nodes(forXPath: "//*[local-name()='nav']")) ?? []
        let tocNav = navs.first {
            guard let element = $0 as? XMLElement else { return false }
            let type = element.attributes?.first { $0.localName == "type" }?.stringValue
            return type == "toc"
        } ?? navs.first
        guard let tocNav,
              let list = (try? tocNav.nodes(forXPath: ".//*[local-name()='ol']"))?.first
        else { return [] }

        var entries: [RawTOCEntry] = []
        walkNavList(list, depth: 0, baseHref: navHref, entries: &entries)
        return entries
    }

    private func walkNavList(_ list: XMLNode, depth: Int, baseHref: String, entries: inout [RawTOCEntry]) {
        for child in list.children ?? [] {
            guard let li = child as? XMLElement, li.localName == "li" else { continue }
            var title: String?
            var href: String?
            var nestedList: XMLElement?
            for sub in li.children ?? [] {
                guard let element = sub as? XMLElement else { continue }
                switch element.localName {
                case "a":
                    title = element.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                    href = element.attribute(forName: "href")?.stringValue
                case "span" where title == nil:
                    title = element.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                case "ol":
                    nestedList = element
                default:
                    break
                }
            }
            if let title, !title.isEmpty {
                let (resolved, fragment) = resolve(href: href, against: baseHref)
                entries.append(RawTOCEntry(
                    entry: TOCEntry(id: entries.count, title: title, chapterIndex: nil, fragment: fragment, depth: depth),
                    rawHref: resolved
                ))
            }
            if let nestedList {
                walkNavList(nestedList, depth: depth + 1, baseHref: baseHref, entries: &entries)
            }
        }
    }

    // MARK: - EPUB 2 NCX

    private func parseNCX(data: Data, ncxHref: String) -> [RawTOCEntry] {
        guard let doc = tidyXML(data),
              let navMap = (try? doc.nodes(forXPath: "//*[local-name()='navMap']"))?.first
        else { return [] }
        var entries: [RawTOCEntry] = []
        walkNavPoints(navMap, depth: 0, baseHref: ncxHref, entries: &entries)
        return entries
    }

    private func walkNavPoints(_ node: XMLNode, depth: Int, baseHref: String, entries: inout [RawTOCEntry]) {
        for child in node.children ?? [] {
            guard let point = child as? XMLElement, point.localName == "navPoint" else { continue }
            let title = (try? point.nodes(forXPath: "./*[local-name()='navLabel']/*[local-name()='text']"))?
                .first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let src = (try? point.nodes(forXPath: "./*[local-name()='content']/@src"))?.first?.stringValue
            if let title, !title.isEmpty {
                let (resolved, fragment) = resolve(href: src, against: baseHref)
                entries.append(RawTOCEntry(
                    entry: TOCEntry(id: entries.count, title: title, chapterIndex: nil, fragment: fragment, depth: depth),
                    rawHref: resolved
                ))
            }
            walkNavPoints(point, depth: depth + 1, baseHref: baseHref, entries: &entries)
        }
    }

    // MARK: - Helpers

    /// Resolves an href relative to the referencing document; returns the
    /// archive-relative path and any fragment identifier.
    private func resolve(href: String?, against baseHref: String) -> (String?, String?) {
        guard var href, !href.isEmpty else { return (nil, nil) }
        var fragment: String?
        if let hash = href.firstIndex(of: "#") {
            fragment = String(href[href.index(after: hash)...])
            href = String(href[..<hash])
        }
        if href.isEmpty { return (baseHref, fragment) }
        let baseDir = (baseHref as NSString).deletingLastPathComponent
        let combined = baseDir.isEmpty ? href : baseDir + "/" + href
        // Collapse "../" components.
        var parts: [String] = []
        for component in combined.split(separator: "/") {
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else if component != "." {
                parts.append(String(component))
            }
        }
        return (parts.joined(separator: "/"), fragment)
    }
}

/// Parses possibly imperfect XML/XHTML, retrying with HTML tidying on failure.
func tidyXML(_ data: Data) -> XMLDocument? {
    if let doc = try? XMLDocument(data: data) { return doc }
    return try? XMLDocument(data: data, options: [.documentTidyHTML])
}
