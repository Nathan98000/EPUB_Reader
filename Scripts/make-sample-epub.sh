#!/bin/zsh
# Generates SampleBooks/sample-book.epub — a small EPUB exercising footnotes,
# citations, tables, captions, block quotes, and a references section.
set -euo pipefail
cd "$(dirname "$0")/.."

STAGE=$(mktemp -d)
mkdir -p "$STAGE/META-INF" "$STAGE/OEBPS/text" SampleBooks

printf 'application/epub+zip' > "$STAGE/mimetype"

cat > "$STAGE/META-INF/container.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
EOF

cat > "$STAGE/OEBPS/content.opf" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>The Art of Sample Books</dc:title>
    <dc:creator>Ada Lovelace</dc:creator>
    <dc:language>en</dc:language>
    <dc:identifier id="uid">urn:uuid:sample-book-0001</dc:identifier>
    <dc:publisher>Local Press</dc:publisher>
    <dc:date>2026-01-01</dc:date>
    <dc:description>A small sample book for exercising the EPUB reader: footnotes, citations, tables, captions, and a references section.</dc:description>
  </metadata>
  <manifest>
    <item id="nav" href="text/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="c3" href="text/ch3.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="c1"/>
    <itemref idref="c2"/>
    <itemref idref="c3"/>
  </spine>
</package>
EOF

cat > "$STAGE/OEBPS/text/nav.xhtml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Contents</title></head>
<body>
  <nav epub:type="toc">
    <ol>
      <li><a href="ch1.xhtml">A Quiet Beginning</a></li>
      <li><a href="ch2.xhtml">Evidence and Footnotes</a></li>
      <li><a href="ch3.xhtml">The End of Things</a></li>
    </ol>
  </nav>
</body>
</html>
EOF

cat > "$STAGE/OEBPS/text/ch1.xhtml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Chapter 1</title></head>
<body>
  <h1>A Quiet Beginning</h1>
  <p>Dr. Winter arrived at the observatory at 3.5 minutes past midnight. The dome stood silent against the stars, and the town below had long since gone to sleep.</p>
  <p>She had been warned about the cold. "Bring two coats," Mr. J. R. Hale had said, "and gloves you can work in." He was right about the gloves.</p>
  <p>The telescope was older than she was. Its mount groaned when she turned the crank, and the finder scope drifted a little to the east. None of that mattered once the eyepiece found Saturn.</p>
  <blockquote><p>We do not look at the sky to feel small. We look to remember how much room there is for wonder.</p></blockquote>
  <p>By dawn she had filled eleven pages of the log. The last entry was a single line: come back tomorrow.</p>
</body>
</html>
EOF

cat > "$STAGE/OEBPS/text/ch2.xhtml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Chapter 2</title></head>
<body>
  <h1>Evidence and Footnotes</h1>
  <p>Long-term observation improves accuracy (Winter, 2024). Repeated measurements reduce error, and independent replication settles arguments (Hale &amp; Winter, 2025). Some claims took decades to verify [12].</p>
  <p>The observatory's archive<sup><a epub:type="noteref" href="#fn1" id="fnref1">1</a></sup> holds every logbook since 1911. Most entries are mundane; a few changed astronomy (Vera et al., 2023).</p>
  <table>
    <caption>Table 1: Nights observed per season.</caption>
    <tr><th>Season</th><th>Nights</th></tr>
    <tr><td>Winter</td><td>41</td></tr>
    <tr><td>Spring</td><td>28</td></tr>
    <tr><td>Summer</td><td>19</td></tr>
  </table>
  <p>Numbers only tell part of the story. The rest lives in marginal notes, coffee stains, and the occasional sketch of a comet done by flashlight.</p>
  <aside epub:type="footnote" id="fn1">
    <p>1. The archive is housed in the basement, two doors past the darkroom.</p>
  </aside>
</body>
</html>
EOF

cat > "$STAGE/OEBPS/text/ch3.xhtml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Chapter 3</title></head>
<body>
  <h1>The End of Things</h1>
  <p>Every observing season ends the same way: the dome closes, the logbook goes to the shelf, and someone promises to fix the crank before autumn. Nobody ever fixes the crank.</p>
  <p>What remains is the record — imperfect, human, and, in its own way, complete.</p>
  <h2>References</h2>
  <p>Winter, A. (2024). Patience as Method. Journal of Long Nights, 12(3), 44–61.</p>
  <p>Hale, J. R., &amp; Winter, A. (2025). Replication on a Budget. Observatory Quarterly, 8(1), 2–19.</p>
  <p>Vera, S., Cole, T., &amp; Marsh, L. (2023). Marginalia That Mattered. Archive Studies, 3(2), 100–118.</p>
</body>
</html>
EOF

OUT="$PWD/SampleBooks/sample-book.epub"
rm -f "$OUT"
(cd "$STAGE" && zip -X -0 "$OUT" mimetype >/dev/null && zip -rX -9 "$OUT" META-INF OEBPS >/dev/null)
rm -rf "$STAGE"
echo "Wrote $OUT"
