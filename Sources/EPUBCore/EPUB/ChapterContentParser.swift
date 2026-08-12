import Foundation

/// Converts one XHTML spine document into classified, sentence-segmented blocks.
/// Display text is derived directly from the EPUB content; nothing is silently
/// discarded — every text-bearing element becomes a block.
public struct ChapterContentParser: Sendable {
    private let segmenter = SentenceSegmenter()

    public init() {}

    public func parseBlocks(fileURL: URL, archiveHref: String) throws -> [Block] {
        try parseContent(fileURL: fileURL, archiveHref: archiveHref).blocks
    }

    /// Parses blocks plus document-level `epub:type` semantics (from the body
    /// and its top-level sections), used for section classification.
    public func parseContent(fileURL: URL, archiveHref: String) throws -> (blocks: [Block], semanticTypes: [String]) {
        let data = try Data(contentsOf: fileURL)
        guard let doc = tidyXML(data) else { return ([], []) }
        let body = (try? doc.nodes(forXPath: "//*[local-name()='body']"))?.first ?? doc.rootElement()
        guard let body else { return ([], []) }

        var semanticTypes: [String] = []
        if let bodyElement = body as? XMLElement,
           let type = bodyElement.attributes?.first(where: { $0.localName == "type" })?.stringValue {
            semanticTypes.append(type)
        }
        for child in body.children ?? [] {
            guard let element = child as? XMLElement,
                  ["section", "div", "article"].contains(element.localName ?? ""),
                  let type = element.attributes?.first(where: { $0.localName == "type" })?.stringValue
            else { continue }
            semanticTypes.append(type)
        }

        let collector = BlockCollector(baseDir: (archiveHref as NSString).deletingLastPathComponent)
        collector.processContainer(body, context: Context())
        collector.flushPending()

        var blocks = collector.blocks
        for i in blocks.indices where blocks[i].sentences.isEmpty {
            // Segment linguistically: footnote/annotation markers must not
            // obscure sentence boundaries, while display ranges keep covering
            // the visible text.
            blocks[i].sentences = segmenter.segment(
                blocks[i].text,
                excludingUTF16Ranges: blocks[i].noteMarkerRanges
            )
        }
        return (blocks, semanticTypes)
    }
}

/// Traversal context carried down the element tree.
private struct Context {
    var inBlockquote = false
    var inFootnote = false
}

private let blockLevelTags: Set<String> = [
    "p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "ul", "ol", "li",
    "table", "figure", "figcaption", "caption", "div", "section", "article",
    "aside", "header", "footer", "main", "nav", "hr", "pre", "dl", "dt", "dd",
]

private final class BlockCollector {
    var blocks: [Block] = []
    let baseDir: String
    /// Image blocks discovered mid-paragraph, emitted after the enclosing block.
    private var pendingImages: [Block] = []
    /// Element ids seen on containers/blocks, attached to the next emitted block
    /// so TOC fragments that target them can be resolved.
    private var carryAnchors: [String] = []

    init(baseDir: String) {
        self.baseDir = baseDir
    }

    func flushPending() {
        blocks.append(contentsOf: pendingImages)
        pendingImages.removeAll()
    }

    /// Walks a container element, dispatching block-level children and folding
    /// any bare inline content runs into implicit paragraphs.
    func processContainer(_ node: XMLNode, context: Context) {
        var inlineRun: [XMLNode] = []

        func flushInlineRun() {
            guard !inlineRun.isEmpty else { return }
            emitBlock(from: inlineRun, kind: defaultKind(for: context), context: context)
            inlineRun.removeAll()
        }

        for child in node.children ?? [] {
            if let element = child as? XMLElement, let name = element.localName, blockLevelTags.contains(name) {
                flushInlineRun()
                dispatchBlockElement(element, name: name, context: context)
            } else {
                inlineRun.append(child)
            }
        }
        flushInlineRun()
    }

    private func defaultKind(for context: Context) -> BlockKind {
        if context.inFootnote { .footnote } else if context.inBlockquote { .blockquote } else { .paragraph }
    }

    private func dispatchBlockElement(_ element: XMLElement, name: String, context: Context) {
        if let id = element.attribute(forName: "id")?.stringValue, !id.isEmpty {
            carryAnchors.append(id)
        }
        switch name {
        case "p", "pre", "dt", "dd":
            let kind: BlockKind = isFootnoteElement(element) ? .footnote : defaultKind(for: context)
            emitBlock(from: element.children ?? [], kind: kind, context: context)
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(String(name.dropFirst())) ?? 1
            emitBlock(from: element.children ?? [], kind: .heading(level: level), context: context)
        case "blockquote":
            var context = context
            context.inBlockquote = true
            processContainer(element, context: context)
        case "ul", "ol", "dl":
            processContainer(element, context: context)
        case "li":
            emitListItem(element, context: context)
        case "figcaption", "caption":
            emitBlock(from: element.children ?? [], kind: .imageCaption, context: context)
        case "table":
            emitTable(element, context: context)
        case "aside", "div", "section", "article", "footer":
            if isFootnoteElement(element) {
                var context = context
                context.inFootnote = true
                processContainer(element, context: context)
            } else {
                processContainer(element, context: context)
            }
        case "figure", "header", "main", "nav":
            processContainer(element, context: context)
        case "hr":
            break
        default:
            processContainer(element, context: context)
        }
    }

    /// A list item becomes one block from its inline content; nested lists recurse.
    private func emitListItem(_ element: XMLElement, context: Context) {
        var inline: [XMLNode] = []
        var nested: [XMLElement] = []
        for child in element.children ?? [] {
            if let sub = child as? XMLElement, let name = sub.localName, ["ul", "ol", "li", "table", "blockquote", "p", "div"].contains(name) {
                nested.append(sub)
            } else {
                inline.append(child)
            }
        }
        emitBlock(from: inline, kind: context.inFootnote ? .footnote : .listItem, context: context)
        for sub in nested {
            if sub.localName == "p" || sub.localName == "div" {
                emitBlock(from: sub.children ?? [], kind: context.inFootnote ? .footnote : .listItem, context: context)
            } else {
                dispatchBlockElement(sub, name: sub.localName ?? "", context: context)
            }
        }
    }

    /// Reads a table row-by-row into a display/speech-friendly text form.
    /// Tables containing nested tables get no text (no usable reading order).
    private func emitTable(_ element: XMLElement, context: Context) {
        if let caption = (try? element.nodes(forXPath: "./*[local-name()='caption']"))?.first as? XMLElement {
            emitBlock(from: caption.children ?? [], kind: .imageCaption, context: context)
        }
        let hasNestedTable = ((try? element.nodes(forXPath: ".//*[local-name()='table']")) ?? []).count > 0
        var rowTexts: [String] = []
        if !hasNestedTable {
            for row in (try? element.nodes(forXPath: ".//*[local-name()='tr']")) ?? [] {
                var cells: [String] = []
                for cell in (try? row.nodes(forXPath: "./*[local-name()='td' or local-name()='th']")) ?? [] {
                    let builder = InlineTextBuilder()
                    appendInline(cell, to: builder, context: context)
                    let text = builder.finished().text
                    if !text.isEmpty { cells.append(text) }
                }
                if !cells.isEmpty {
                    var line = cells.joined(separator: ", ")
                    if !line.hasSuffix(".") { line += "." }
                    rowTexts.append(line)
                }
            }
        }
        let text = rowTexts.joined(separator: "\n")
        if !text.isEmpty || hasNestedTable {
            blocks.append(Block(kind: .table, text: text))
            flushPending()
        }
    }

    /// Builds one block's text from inline nodes, tracking note-marker ranges
    /// and emitting any inline images afterward.
    private func emitBlock(from nodes: [XMLNode], kind: BlockKind, context: Context) {
        let builder = InlineTextBuilder()
        for node in nodes {
            appendInline(node, to: builder, context: context)
        }
        let result = builder.finished()
        if !result.text.isEmpty {
            blocks.append(Block(
                kind: kind,
                text: result.text,
                noteMarkerRanges: result.markerRanges,
                anchorIDs: carryAnchors + result.anchorIDs
            ))
            carryAnchors.removeAll()
        }
        flushPending()
    }

    /// Recursively appends an inline node's text to the builder.
    private func appendInline(_ node: XMLNode, to builder: InlineTextBuilder, context: Context) {
        if node.kind == .text {
            builder.append(node.stringValue ?? "")
            return
        }
        guard let element = node as? XMLElement else { return }
        let name = element.localName ?? ""
        if let id = element.attribute(forName: "id")?.stringValue, !id.isEmpty {
            builder.anchorIDs.append(id)
        }
        switch name {
        case "script", "style":
            return
        case "br":
            builder.forceBreak()
        case "img", "image":
            let src = element.attribute(forName: "src")?.stringValue
                ?? element.attributes?.first { $0.localName == "href" }?.stringValue
            if let src {
                pendingImages.append(Block(
                    kind: .image,
                    text: "",
                    imagePath: resolvePath(src),
                    altText: element.attribute(forName: "alt")?.stringValue
                ))
            }
        case "sup", "a":
            let start = builder.utf16Length
            for child in element.children ?? [] {
                appendInline(child, to: builder, context: context)
            }
            let end = builder.utf16Length
            if end > start, isNoteMarker(element, textLength: end - start, builder: builder, start: start) {
                let range = NSRange(location: start, length: end - start)
                // A noteref <a> nested in a <sup> would otherwise record twice.
                if builder.markerRanges.last != range {
                    builder.markerRanges.append(range)
                }
            }
        default:
            for child in element.children ?? [] {
                appendInline(child, to: builder, context: context)
            }
        }
    }

    /// Conservative test for footnote/endnote reference markers.
    private func isNoteMarker(_ element: XMLElement, textLength: Int, builder: InlineTextBuilder, start: Int) -> Bool {
        if epubType(of: element)?.contains("noteref") == true { return true }
        if element.attribute(forName: "role")?.stringValue == "doc-noteref" { return true }
        if let nested = (try? element.nodes(forXPath: ".//*[local-name()='a']"))?.first as? XMLElement,
           epubType(of: nested)?.contains("noteref") == true {
            return true
        }
        // Bare <sup>12</sup> or <sup>[3]</sup> or <sup>*</sup> style markers.
        if element.localName == "sup", textLength <= 6 {
            let text = builder.substring(fromUTF16Offset: start)
            return text.wholeMatch(of: /\[?\d{1,4}\]?|[*†‡§¶]+/) != nil
        }
        return false
    }

    private func isFootnoteElement(_ element: XMLElement) -> Bool {
        if let type = epubType(of: element),
           type.contains("footnote") || type.contains("endnote") || type.contains("rearnote") {
            return true
        }
        if let role = element.attribute(forName: "role")?.stringValue,
           ["doc-footnote", "doc-endnote"].contains(role) {
            return true
        }
        if let cls = element.attribute(forName: "class")?.stringValue?.lowercased(),
           cls.contains("footnote") || cls.contains("endnote") {
            return true
        }
        return false
    }

    private func epubType(of element: XMLElement) -> String? {
        element.attributes?.first { $0.localName == "type" }?.stringValue
    }

    private func resolvePath(_ src: String) -> String {
        let combined = baseDir.isEmpty ? src : baseDir + "/" + src
        var parts: [String] = []
        for component in combined.split(separator: "/") {
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else if component != "." {
                parts.append(String(component))
            }
        }
        return parts.joined(separator: "/")
    }
}

/// Accumulates inline text with whitespace collapsing and soft-hyphen removal,
/// while tracking UTF-16 offsets so marker ranges stay valid.
private final class InlineTextBuilder {
    private(set) var text = ""
    var markerRanges: [NSRange] = []
    var anchorIDs: [String] = []
    private var pendingSpace = false

    var utf16Length: Int { text.utf16.count }

    func append(_ raw: String) {
        let cleaned = raw.replacing("\u{00AD}", with: "")
        guard !cleaned.isEmpty else { return }
        if let first = cleaned.unicodeScalars.first, CharacterSet.whitespacesAndNewlines.contains(first) {
            pendingSpace = !text.isEmpty
        }
        // Words are re-joined with single spaces; adjacent inline elements with
        // no whitespace between them stay joined (e.g. "<em>word</em>s").
        var first = true
        for word in cleaned.split(whereSeparator: \.isWhitespace) {
            if pendingSpace || !first {
                text += " "
            }
            pendingSpace = false
            first = false
            text += word
        }
        if let last = cleaned.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) {
            pendingSpace = !text.isEmpty
        }
    }

    /// A `<br>` becomes a single space (line breaks are not sentence breaks).
    func forceBreak() {
        pendingSpace = !text.isEmpty
    }

    func substring(fromUTF16Offset offset: Int) -> String {
        let utf16 = text.utf16
        guard let start = utf16.index(utf16.startIndex, offsetBy: offset, limitedBy: utf16.endIndex),
              let stringStart = String.Index(start, within: text)
        else { return "" }
        return String(text[stringStart...])
    }

    struct Result {
        var text: String
        var markerRanges: [NSRange]
        var anchorIDs: [String]
    }

    func finished() -> Result {
        Result(text: text, markerRanges: markerRanges, anchorIDs: anchorIDs)
    }
}
