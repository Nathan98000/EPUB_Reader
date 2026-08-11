import Foundation
import Testing
@testable import EPUBCore

@Suite struct SegmentationTests {
    let segmenter = SentenceSegmenter()

    @Test func abbreviationsAndDecimalsStayTogether() {
        let sentences = segmenter.segment("Dr. Smith arrived at 3.5 minutes. He left at 4 p.m. sharp.")
        #expect(sentences.count == 2)
        #expect(sentences[0].text == "Dr. Smith arrived at 3.5 minutes.")
    }

    @Test func initialsAreMerged() {
        let sentences = segmenter.segment("Then Mr. J. R. Tolkien left the room. He was tired.")
        #expect(sentences.count == 2)
        #expect(sentences[0].text.contains("Tolkien"))
    }

    @Test func quotationsAndParentheses() {
        let sentences = segmenter.segment("He said \"hello there.\" Then he (quietly) left. Done.")
        #expect(sentences.count == 3)
    }

    @Test func ellipsisDoesNotOverSplit() {
        let sentences = segmenter.segment("Well… maybe. Or maybe not.")
        #expect(sentences.count == 2)
    }

    @Test func rangesMapBackToSourceText() {
        let text = "One two. Three four. Five."
        let sentences = segmenter.segment(text)
        #expect(sentences.count == 3)
        for sentence in sentences {
            let swiftRange = Range(sentence.range, in: text)
            #expect(swiftRange != nil)
            #expect(String(text[swiftRange!]) == sentence.text)
        }
    }

    @Test func emptyAndWhitespaceInput() {
        #expect(segmenter.segment("").isEmpty)
        #expect(segmenter.segment("   \n  ").isEmpty)
    }

    @Test func citationsDoNotSplitSentences() {
        let sentences = segmenter.segment("This was shown (Smith et al., 2021) in prior work. More text.")
        #expect(sentences.count == 2)
    }
}

@Suite struct CitationDetectorTests {
    let detector = CitationDetector()

    private func detected(_ text: String) -> [String] {
        detector.citationRanges(in: text).compactMap { range in
            Range(range, in: text).map { String(text[$0]) }
        }
    }

    @Test func authorYearForms() {
        #expect(detected("As shown (Smith, 2021) here.") == ["(Smith, 2021)"])
        #expect(detected("As shown (Smith & Jones, 2021) here.") == ["(Smith & Jones, 2021)"])
        #expect(detected("As shown (Smith et al., 2021) here.") == ["(Smith et al., 2021)"])
        #expect(detected("Prior work (Smith, 2021, p. 14) agrees.") == ["(Smith, 2021, p. 14)"])
        #expect(detected("Two (Smith 2021; Jones 2022) sources.") == ["(Smith 2021; Jones 2022)"])
    }

    @Test func numericBrackets() {
        #expect(detected("This is known [12] to work.") == ["[12]"])
        #expect(detected("Studies [3–7] agree.") == ["[3–7]"])
        #expect(detected("Studies [1, 4, 9] agree.") == ["[1, 4, 9]"])
    }

    @Test func bareYearAfterName() {
        #expect(detected("Smith (2021) argued otherwise.") == [" (2021)"])
    }

    @Test func ordinaryParentheticalsAreLeftAlone() {
        #expect(detected("He left (quietly) that night.").isEmpty)
        #expect(detected("The result (which surprised everyone) held.").isEmpty)
        #expect(detected("It happened (in the spring of that year) again.").isEmpty)
        #expect(detected("A very large sum (billions of dollars) was spent.").isEmpty)
    }
}

@Suite struct PronunciationTests {
    @Test func wholeWordReplacement() {
        let rules = [PronunciationRule(written: "Csikszentmihalyi", spoken: "cheeks-sent-me-high")]
        let output = PronunciationApplier.apply(rules, to: "Csikszentmihalyi wrote about flow.")
        #expect(output == "cheeks-sent-me-high wrote about flow.")
    }

    @Test func noPartialWordReplacement() {
        let rules = [PronunciationRule(written: "cat", spoken: "kitty")]
        let output = PronunciationApplier.apply(rules, to: "The catalog lists a cat and a scatter plot.")
        #expect(output == "The catalog lists a kitty and a scatter plot.")
    }

    @Test func caseInsensitiveByDefault() {
        let rules = [PronunciationRule(written: "sql", spoken: "sequel")]
        #expect(PronunciationApplier.apply(rules, to: "SQL is used. Sql too.") == "sequel is used. sequel too.")
    }

    @Test func longerRulesWin() {
        let rules = [
            PronunciationRule(written: "York", spoken: "Jork"),
            PronunciationRule(written: "New York City", spoken: "Big Apple"),
        ]
        #expect(PronunciationApplier.apply(rules, to: "I love New York City.") == "I love Big Apple.")
    }

    @Test func multiWordAndPunctuationAdjacent() {
        let rules = [PronunciationRule(written: "et al.", spoken: "and others")]
        let output = PronunciationApplier.apply(rules, to: "Smith et al. found this.")
        #expect(output == "Smith and others found this.")
    }
}

@Suite struct ReferenceSectionTests {
    @Test func marksBlocksAfterReferencesHeading() {
        var blocks = [
            Block(kind: .paragraph, text: "Normal prose about references in passing."),
            Block(kind: .heading(level: 2), text: "References"),
            Block(kind: .paragraph, text: "Smith, J. (2021). A Study."),
            Block(kind: .paragraph, text: "Jones, K. (2020). Another."),
        ]
        ReferenceSectionDetector.markReferenceSections(in: &blocks)
        #expect(!blocks[0].isInReferenceSection)
        #expect(blocks[1].isInReferenceSection)
        #expect(blocks[2].isInReferenceSection)
        #expect(blocks[3].isInReferenceSection)
    }

    @Test func sectionEndsAtNextSameLevelHeading() {
        var blocks = [
            Block(kind: .heading(level: 2), text: "Bibliography"),
            Block(kind: .paragraph, text: "An entry."),
            Block(kind: .heading(level: 2), text: "Appendix"),
            Block(kind: .paragraph, text: "Appendix prose."),
        ]
        ReferenceSectionDetector.markReferenceSections(in: &blocks)
        #expect(blocks[1].isInReferenceSection)
        #expect(!blocks[2].isInReferenceSection)
        #expect(!blocks[3].isInReferenceSection)
    }

    @Test func proseMentioningReferencesIsNotSkipped() {
        var blocks = [
            Block(kind: .paragraph, text: "The references were extensive."),
            Block(kind: .heading(level: 2), text: "Chapter About References"),
            Block(kind: .paragraph, text: "More prose."),
        ]
        ReferenceSectionDetector.markReferenceSections(in: &blocks)
        #expect(blocks.allSatisfy { !$0.isInReferenceSection })
    }
}

@Suite struct SpeechPreprocessorTests {
    let preprocessor = SpeechPreprocessor()
    let segmenter = SentenceSegmenter()

    @Test func skipRulesByBlockKind() {
        var settings = SkipSettings()
        settings.skipFootnotes = true
        settings.skipTables = true
        settings.skipImageCaptions = true
        settings.skipReferences = true

        #expect(preprocessor.shouldSkipBlock(Block(kind: .footnote, text: "note"), settings: settings))
        #expect(preprocessor.shouldSkipBlock(Block(kind: .table, text: "a, b."), settings: settings))
        #expect(preprocessor.shouldSkipBlock(Block(kind: .imageCaption, text: "Fig 1"), settings: settings))
        #expect(preprocessor.shouldSkipBlock(Block(kind: .paragraph, text: "x", isInReferenceSection: true), settings: settings))
        #expect(!preprocessor.shouldSkipBlock(Block(kind: .paragraph, text: "x"), settings: settings))

        // Images never speak, but tables/captions do when not skipped.
        #expect(preprocessor.shouldSkipBlock(Block(kind: .image, text: ""), settings: SkipSettings()))
        #expect(!preprocessor.shouldSkipBlock(Block(kind: .table, text: "a, b."), settings: SkipSettings()))
    }

    @Test func citationRemovalFromSpeechOnly() {
        var settings = SkipSettings()
        settings.skipCitations = true
        let text = "Research shows this works (Smith et al., 2021). Later studies agree."
        var block = Block(kind: .paragraph, text: text)
        block.sentences = segmenter.segment(text)
        let spoken = preprocessor.speechText(for: block.sentences[0], in: block, settings: settings, pronunciationRules: [])
        #expect(spoken == "Research shows this works.")
        // Display text untouched:
        #expect(block.text == text)
    }

    @Test func noteMarkerRemoval() {
        var settings = SkipSettings()
        settings.skipFootnotes = true
        let text = "Some text with a marker1 in the middle."
        let markerRange = (text as NSString).range(of: "1")
        var block = Block(kind: .paragraph, text: text, noteMarkerRanges: [markerRange])
        block.sentences = segmenter.segment(text)
        let spoken = preprocessor.speechText(for: block.sentences[0], in: block, settings: settings, pronunciationRules: [])
        #expect(spoken == "Some text with a marker in the middle.")
    }

    @Test func normalization() {
        #expect(preprocessor.normalize("a\u{00AD}b   c\n\nd") == "ab c d")
        #expect(preprocessor.normalize("kept () empty [ ] removed") == "kept empty removed")
    }

    @Test func fullySkippedSentenceReturnsNil() {
        var settings = SkipSettings()
        settings.skipCitations = true
        let text = "[12]"
        var block = Block(kind: .paragraph, text: text)
        block.sentences = segmenter.segment(text)
        let spoken = preprocessor.speechText(for: block.sentences[0], in: block, settings: settings, pronunciationRules: [])
        #expect(spoken == nil)
    }
}
