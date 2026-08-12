import Foundation
import Testing
@testable import EPUBCore

/// Section classification: EPUB semantics first, conservative title
/// heuristics second, unknown (= main) otherwise.
@Suite struct SectionClassifierTests {
    @Test func epubSemanticsAreRespected() {
        #expect(SectionClassifier.classify(semanticTypes: ["bodymatter chapter"], title: "Notes", spineFraction: 0.9) == .mainContent)
        #expect(SectionClassifier.classify(semanticTypes: ["backmatter"], title: "Whatever", spineFraction: 0.5) == .backMatter(.other))
        #expect(SectionClassifier.classify(semanticTypes: ["bibliography"], title: "Sources", spineFraction: 0.9) == .backMatter(.bibliography))
        #expect(SectionClassifier.classify(semanticTypes: ["index"], title: "X", spineFraction: 0.95) == .backMatter(.index))
        #expect(SectionClassifier.classify(semanticTypes: ["appendix"], title: "Extra", spineFraction: 0.8) == .backMatter(.appendix))
        #expect(SectionClassifier.classify(semanticTypes: ["titlepage"], title: "T", spineFraction: 0.0) == .frontMatter)
        // Semantics beat titles: an epub:type=chapter named "Index" stays main.
        #expect(SectionClassifier.classify(semanticTypes: ["chapter"], title: "Index", spineFraction: 0.9) == .mainContent)
    }

    @Test func backMatterTitles() {
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Notes", spineFraction: 0.9) == .backMatter(.notes))
        #expect(SectionClassifier.classify(semanticTypes: [], title: "References", spineFraction: 0.9) == .backMatter(.references))
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Bibliography", spineFraction: 0.9) == .backMatter(.bibliography))
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Works Cited", spineFraction: 0.9) == .backMatter(.bibliography))
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Index", spineFraction: 0.95) == .backMatter(.index))
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Glossary", spineFraction: 0.9) == .backMatter(.glossary))
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Appendix A: Data Tables", spineFraction: 0.85) == .backMatter(.appendix))
        #expect(SectionClassifier.classify(semanticTypes: [], title: "APPENDICES", spineFraction: 0.85) == .backMatter(.appendix))
        #expect(SectionClassifier.classify(semanticTypes: [], title: "APPENDIX: Donald E. Brown’s List of Human Universals", spineFraction: 0.9) == .backMatter(.appendix))
        // But a title merely *starting* with the letters stays main.
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Appendixes of the Mind", spineFraction: 0.9) == .unknown)
    }

    @Test func headingFalsePositivesStayMain() {
        // A chapter titled with a phrase merely *containing* a keyword is not
        // back matter — matching is exact/prefix, never substring.
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Notes on the Experiment", spineFraction: 0.4) == .unknown)
        #expect(SectionClassifier.classify(semanticTypes: [], title: "The Reference Problem", spineFraction: 0.5) == .unknown)
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Chapter 7: An Index of Suspicion", spineFraction: 0.5) == .unknown)
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Chapter 3", spineFraction: 0.3) == .unknown)
        #expect(SectionRole.unknown.countsAsMainContent)
    }

    @Test func positionGatesLateAndEarlyTitles() {
        // Acknowledgments at the end = back matter; near the front = unknown.
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Acknowledgments", spineFraction: 0.95) == .backMatter(.acknowledgments))
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Acknowledgments", spineFraction: 0.05) == .unknown)
        // Front-matter titles early = front matter; a mid-book "Contents"
        // heading is left alone.
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Copyright", spineFraction: 0.0) == .frontMatter)
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Contents", spineFraction: 0.02) == .frontMatter)
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Copyright", spineFraction: 0.5) == .unknown)
    }

    @Test func substantiveFrontSectionsCountAsMain() {
        // Preface/introduction/foreword are reading content, not exclusions.
        #expect(SectionClassifier.classify(semanticTypes: ["preface"], title: "Preface", spineFraction: 0.03) == .mainContent)
        #expect(SectionClassifier.classify(semanticTypes: ["introduction"], title: "Introduction", spineFraction: 0.05) == .mainContent)
        #expect(SectionClassifier.classify(semanticTypes: [], title: "Introduction", spineFraction: 0.05) == .unknown)
    }
}

/// Progress under both scopes: stable, semantic, clamped.
@Suite struct ProgressCalculatorTests {
    private func chapter(_ index: Int, sentences: Int, role: SectionRole) -> Chapter {
        let segmenter = SentenceSegmenter()
        let text = Array(repeating: "A sentence here.", count: sentences).joined(separator: " ")
        var block = Block(kind: .paragraph, text: text)
        block.sentences = segmenter.segment(text)
        precondition(block.sentences.count == sentences)
        return Chapter(index: index, href: "c\(index).xhtml", title: "C\(index)", blocks: [block], role: role)
    }

    private func pos(_ c: Int, _ s: Int) -> TextPosition {
        TextPosition(chapterIndex: c, blockIndex: 0, sentenceIndex: s)
    }

    @Test func simpleBookScopesAgree() {
        // Chapters only: both scopes essentially identical.
        let calc = ProgressCalculator(chapters: [
            chapter(0, sentences: 10, role: .unknown),
            chapter(1, sentences: 10, role: .unknown),
            chapter(2, sentences: 10, role: .unknown),
        ])
        for position in [pos(0, 0), pos(1, 5), pos(2, 9)] {
            let entire = calc.progress(at: position, scope: .entireBook)
            let main = calc.progress(at: position, scope: .mainContentOnly)
            #expect(abs(entire - main) < 0.0001)
        }
    }

    @Test func academicBookExcludesBackMatter() {
        // 85 main + 15 back-matter sentences.
        let calc = ProgressCalculator(chapters: [
            chapter(0, sentences: 85, role: .mainContent),
            chapter(1, sentences: 5, role: .backMatter(.notes)),
            chapter(2, sentences: 5, role: .backMatter(.references)),
            chapter(3, sentences: 5, role: .backMatter(.index)),
        ])
        // End of the last main chapter ≈ 100% main-only, 85% entire.
        let endOfMain = pos(0, 84)
        #expect(calc.progress(at: endOfMain, scope: .mainContentOnly) > 0.98)
        #expect(abs(calc.progress(at: endOfMain, scope: .entireBook) - 0.84) < 0.01)

        // Entering back matter: main-only pinned at exactly 100%.
        for position in [pos(1, 0), pos(2, 3), pos(3, 4)] {
            #expect(calc.progress(at: position, scope: .mainContentOnly) == 1.0)
        }
        // Entire-book keeps rising instead.
        #expect(calc.progress(at: pos(3, 4), scope: .entireBook) > 0.98)
    }

    @Test func appendixBookReaches100AtLastChapter() {
        let calc = ProgressCalculator(chapters: [
            chapter(0, sentences: 40, role: .unknown),
            chapter(1, sentences: 40, role: .unknown),
            chapter(2, sentences: 10, role: .backMatter(.appendix)),
            chapter(3, sentences: 10, role: .backMatter(.appendix)),
        ])
        #expect(calc.progress(at: pos(1, 39), scope: .mainContentOnly) > 0.98)
        #expect(calc.progress(at: pos(2, 0), scope: .mainContentOnly) == 1.0)
        #expect(calc.progress(at: pos(3, 9), scope: .mainContentOnly) == 1.0) // never exceeds
    }

    @Test func frontMatterClampsToZero() {
        let calc = ProgressCalculator(chapters: [
            chapter(0, sentences: 10, role: .frontMatter),
            chapter(1, sentences: 90, role: .mainContent),
        ])
        #expect(calc.progress(at: pos(0, 5), scope: .mainContentOnly) == 0.0)
        #expect(calc.progress(at: pos(0, 5), scope: .entireBook) > 0.0)
        #expect(calc.progress(at: pos(1, 0), scope: .mainContentOnly) == 0.0)
        #expect(calc.progress(at: pos(1, 89), scope: .mainContentOnly) > 0.98)
    }

    @Test func noMainContentFallsBackToEntireBook() {
        let calc = ProgressCalculator(chapters: [
            chapter(0, sentences: 10, role: .backMatter(.notes)),
            chapter(1, sentences: 10, role: .backMatter(.index)),
        ])
        let position = pos(1, 0)
        #expect(calc.progress(at: position, scope: .mainContentOnly)
                == calc.progress(at: position, scope: .entireBook))
    }

    @Test func scopeSwitchNeverMovesTheCursor() {
        // The same TextPosition yields two different percentages — the cursor
        // itself is untouched input.
        let calc = ProgressCalculator(chapters: [
            chapter(0, sentences: 64, role: .mainContent),
            chapter(1, sentences: 36, role: .backMatter(.references)),
        ])
        let position = pos(0, 63)
        let entire = calc.progress(at: position, scope: .entireBook)
        let main = calc.progress(at: position, scope: .mainContentOnly)
        #expect(abs(entire - 0.63) < 0.01)
        #expect(main > 0.98)
    }
}

@Suite struct PlaybackSpeedTests {
    @Test func incrementsAndDecrements() {
        #expect(PlaybackSpeed.increased(from: 1.0) == 1.1)
        #expect(PlaybackSpeed.increased(from: 1.1) == 1.2)
        #expect(PlaybackSpeed.decreased(from: 1.2) == 1.1)
        #expect(PlaybackSpeed.decreased(from: 1.1) == 1.0)
    }

    @Test func clampsWithoutWrapping() {
        #expect(PlaybackSpeed.decreased(from: 0.5) == 0.5)
        #expect(PlaybackSpeed.decreased(from: 0.55) == 0.5)
        #expect(PlaybackSpeed.increased(from: 4.0) == 4.0)
        #expect(PlaybackSpeed.increased(from: 3.95) == 4.0)
    }

    @Test func noFloatingPointDrift() {
        var speed = 0.5
        for _ in 0..<35 { speed = PlaybackSpeed.increased(from: speed) }
        #expect(speed == 4.0)
        for _ in 0..<35 { speed = PlaybackSpeed.decreased(from: speed) }
        #expect(speed == 0.5)
    }
}
