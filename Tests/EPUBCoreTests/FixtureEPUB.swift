import Foundation
import ZIPFoundation

/// Builds a small but structurally realistic EPUB 3 on disk for tests.
enum FixtureEPUB {
    static let chapter1 = """
    <?xml version="1.0" encoding="UTF-8"?>
    <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
    <head><title>Chapter 1</title></head>
    <body>
      <section id="ch1">
        <h1>The Beginning</h1>
        <p>Dr. Smith arrived at 3.5 minutes past noon. It was a warm day.</p>
        <p>Research shows this works (Smith et al., 2021). Later studies agree [12].</p>
        <p>Some text with a footnote marker<sup><a epub:type="noteref" href="#fn1">1</a></sup> in the middle.</p>
        <blockquote><p>To be, or not to be.</p></blockquote>
        <ul><li>First item</li><li>Second item</li></ul>
        <figure>
          <img src="../images/pic.png" alt="A picture"/>
          <figcaption>Figure 1: A caption.</figcaption>
        </figure>
        <table>
          <tr><th>Name</th><th>Age</th></tr>
          <tr><td>Ada</td><td>36</td></tr>
        </table>
        <aside epub:type="footnote" id="fn1"><p>1. This is the footnote text.</p></aside>
      </section>
    </body>
    </html>
    """

    static let chapter2 = """
    <?xml version="1.0" encoding="UTF-8"?>
    <html xmlns="http://www.w3.org/1999/xhtml">
    <head><title>Chapter 2</title></head>
    <body>
      <h1 id="second">The Middle</h1>
      <p>He mentioned the references in passing, which is fine.</p>
      <h2>References</h2>
      <p>Smith, J. (2021). A Study. Journal of Things, 4(2), 1–10.</p>
      <p>Jones, K. (2020). Another Study. Press.</p>
    </body>
    </html>
    """

    static let nav = """
    <?xml version="1.0" encoding="UTF-8"?>
    <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
    <head><title>Contents</title></head>
    <body>
      <nav epub:type="toc">
        <ol>
          <li><a href="chapter1.xhtml">The Beginning</a></li>
          <li><a href="chapter2.xhtml">The Middle</a>
            <ol><li><a href="chapter2.xhtml#second">A Subsection</a></li></ol>
          </li>
        </ol>
      </nav>
    </body>
    </html>
    """

    static let opf = """
    <?xml version="1.0" encoding="UTF-8"?>
    <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:title>Test Book</dc:title>
        <dc:creator>Jane Author</dc:creator>
        <dc:language>en</dc:language>
        <dc:identifier id="uid">urn:uuid:12345</dc:identifier>
        <dc:publisher>Test Press</dc:publisher>
        <dc:date>2024-01-01</dc:date>
        <dc:description>A test description.</dc:description>
      </metadata>
      <manifest>
        <item id="nav" href="text/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        <item id="c1" href="text/chapter1.xhtml" media-type="application/xhtml+xml"/>
        <item id="c2" href="text/chapter2.xhtml" media-type="application/xhtml+xml"/>
        <item id="cover-img" href="images/cover.png" media-type="image/png" properties="cover-image"/>
        <item id="pic" href="images/pic.png" media-type="image/png"/>
      </manifest>
      <spine>
        <itemref idref="c1"/>
        <itemref idref="c2"/>
      </spine>
    </package>
    """

    static let container = """
    <?xml version="1.0" encoding="UTF-8"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles>
        <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
      </rootfiles>
    </container>
    """

    /// A 1×1 transparent PNG.
    static let pngData = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )!

    /// Writes the fixture EPUB to a temp location and returns its URL.
    static func write(to directory: URL) throws -> URL {
        let staging = directory.appending(path: "staging")
        let fm = FileManager.default
        try fm.createDirectory(at: staging.appending(path: "META-INF"), withIntermediateDirectories: true)
        try fm.createDirectory(at: staging.appending(path: "OEBPS/text"), withIntermediateDirectories: true)
        try fm.createDirectory(at: staging.appending(path: "OEBPS/images"), withIntermediateDirectories: true)

        try "application/epub+zip".write(to: staging.appending(path: "mimetype"), atomically: true, encoding: .utf8)
        try container.write(to: staging.appending(path: "META-INF/container.xml"), atomically: true, encoding: .utf8)
        try opf.write(to: staging.appending(path: "OEBPS/content.opf"), atomically: true, encoding: .utf8)
        try nav.write(to: staging.appending(path: "OEBPS/text/nav.xhtml"), atomically: true, encoding: .utf8)
        try chapter1.write(to: staging.appending(path: "OEBPS/text/chapter1.xhtml"), atomically: true, encoding: .utf8)
        try chapter2.write(to: staging.appending(path: "OEBPS/text/chapter2.xhtml"), atomically: true, encoding: .utf8)
        try pngData.write(to: staging.appending(path: "OEBPS/images/cover.png"))
        try pngData.write(to: staging.appending(path: "OEBPS/images/pic.png"))

        let epubURL = directory.appending(path: "fixture.epub")
        try? fm.removeItem(at: epubURL)
        let archive = try Archive(url: epubURL, accessMode: .create)
        // mimetype first, uncompressed, per spec.
        try archive.addEntry(with: "mimetype", relativeTo: staging, compressionMethod: .none)
        for path in ["META-INF/container.xml", "OEBPS/content.opf", "OEBPS/text/nav.xhtml",
                     "OEBPS/text/chapter1.xhtml", "OEBPS/text/chapter2.xhtml",
                     "OEBPS/images/cover.png", "OEBPS/images/pic.png"] {
            try archive.addEntry(with: path, relativeTo: staging, compressionMethod: .deflate)
        }
        return epubURL
    }
}
