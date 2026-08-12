import Foundation
import Testing
@testable import EPUBCore

/// Regression suite: footnote/annotation markers are document annotations,
/// not sentence text — they must not merge adjacent sentences, and inline
/// markers must not split a sentence. Runs through the real XHTML parser.
@Suite struct FootnoteSegmentationTests {
    /// Parses one XHTML body fragment through ChapterContentParser.
    private func parse(_ bodyFragment: String) throws -> [Block] {
        let html = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>T</title></head>
        <body>\(bodyFragment)</body>
        </html>
        """
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "FootnoteSeg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "c.xhtml")
        try html.write(to: file, atomically: true, encoding: .utf8)
        return try ChapterContentParser().parseBlocks(fileURL: file, archiveHref: "c.xhtml")
    }

    private func sentences(of blocks: [Block]) -> [String] {
        blocks.flatMap { block in block.sentences.map(\.text) }
    }

    @Test func superscriptAfterPunctuation() throws {
        let blocks = try parse("<p>First sentence.<sup>1</sup> Second sentence.</p>")
        let result = sentences(of: blocks)
        #expect(result.count == 2)
        #expect(result[0] == "First sentence.")
        #expect(result[1] == "Second sentence.")
    }

    @Test func linkedEPUBFootnote() throws {
        let blocks = try parse("""
        <p>
        First sentence.<sup><a epub:type="noteref" href="#fn1">1</a></sup>
        Second sentence.
        </p>
        """)
        let result = sentences(of: blocks)
        #expect(result.count == 2)
        #expect(result[0] == "First sentence.")
        #expect(result[1] == "Second sentence.")
    }

    @Test func superscriptBeforePunctuation() throws {
        let blocks = try parse("<p>First sentence<sup>1</sup>. Second sentence.</p>")
        let result = sentences(of: blocks)
        #expect(result.count == 2)
        // The marker sits inside the first sentence's display range.
        #expect(result[0] == "First sentence1.")
        #expect(result[1] == "Second sentence.")
    }

    @Test func symbolFootnote() throws {
        let blocks = try parse("<p>First sentence.<sup>*</sup> Second sentence.</p>")
        let result = sentences(of: blocks)
        #expect(result.count == 2)
        #expect(result[0] == "First sentence.")
        #expect(result[1] == "Second sentence.")
    }

    @Test func footnoteInsideSentenceDoesNotSplit() throws {
        let blocks = try parse("<p>The reported result<sup>2</sup> was significant.</p>")
        let result = sentences(of: blocks)
        #expect(result.count == 1)
        #expect(result[0] == "The reported result2 was significant.")
    }

    @Test func multipleMarkersAcrossParagraph() throws {
        let blocks = try parse("""
        <p>Alpha claim.<sup>1</sup> Beta follows<sup>2</sup> mid-sentence. Gamma ends.<sup><a epub:type="noteref" href="#fn3">3</a></sup></p>
        """)
        let result = sentences(of: blocks)
        #expect(result.count == 3)
        #expect(result[0] == "Alpha claim.")
        #expect(result[1] == "Beta follows2 mid-sentence.")
        #expect(result[2] == "Gamma ends.")
    }

    @Test func sentenceRangesMapBackToDisplayText() throws {
        let blocks = try parse("<p>First sentence.<sup>1</sup> Second sentence.</p>")
        let block = try #require(blocks.first)
        for sentence in block.sentences {
            let nsText = block.text as NSString
            #expect(nsText.substring(with: sentence.range) == sentence.text)
        }
        // Neighboring sentence highlight ranges must not overlap.
        if block.sentences.count == 2 {
            let first = block.sentences[0].range
            let second = block.sentences[1].range
            #expect(first.location + first.length <= second.location)
        }
    }

    @Test func speechPipelineStillRemovesMarkersWhenSkipping() throws {
        let blocks = try parse("<p>The reported result<sup>2</sup> was significant.</p>")
        let block = try #require(blocks.first)
        var settings = SkipSettings()
        settings.skipFootnotes = true
        let spoken = SpeechPreprocessor().speechText(
            for: block.sentences[0], in: block, settings: settings, pronunciationRules: []
        )
        #expect(spoken == "The reported result was significant.")
        // Display text untouched.
        #expect(block.text == "The reported result2 was significant.")
    }

    @Test func directSegmenterExclusionAPI() {
        let segmenter = SentenceSegmenter()
        let text = "First sentence.1 Second sentence."
        let marker = (text as NSString).range(of: "1")
        let result = segmenter.segment(text, excludingUTF16Ranges: [marker])
        #expect(result.map(\.text) == ["First sentence.", "Second sentence."])
        // Empty/invalid marker lists degrade to plain segmentation.
        #expect(segmenter.segment(text, excludingUTF16Ranges: []).count
                == segmenter.segment(text).count)
    }
}
