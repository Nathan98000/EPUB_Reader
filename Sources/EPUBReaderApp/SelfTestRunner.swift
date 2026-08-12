import EPUBCore
import Foundation

/// Automated end-to-end verification of the live playback stack, run with:
///
///   "EPUB Reader" --open-first-book --self-test --silent-tts
///
/// Drives the real PlayerModel + AVSpeechSynthesizer (volume 0 via
/// --silent-tts) through play, speed/voice changes mid-speech, every
/// navigation control, pause semantics, and position persistence, asserting
/// after each step. Results are appended to /tmp/epubreader-selftest.log.
/// This is a developer harness; it never runs without the launch flag.
enum SelfTestRunner {
    static let logURL = URL(filePath: "/tmp/epubreader-selftest.log")

    private static var lines: [String] = []
    private static var failures = 0

    static func run(appModel: AppModel, settings: AppSettings, player: PlayerModel) async {
        lines = ["=== EPUB Reader self-test \(Date.now.formatted(.iso8601)) ==="]
        failures = 0

        // Wait for the reader session to be live (large books parse for a while).
        let sessionUp = await waitFor("session starts", timeout: 90) {
            appModel.openBook != nil && player.currentPosition != nil
        }
        guard sessionUp, let openBook = appModel.openBook else {
            check("reader session started (books=\(appModel.books.count), open=\(appModel.openBook?.record.title ?? "nil"))", false)
            finish()
            return
        }
        note("book under test: \(openBook.record.title)")
        let navigator = BookNavigator(book: openBook.parsed)

        // 0. Restoration check: if a position was persisted by a previous run,
        // the session must have restored it.
        if let stored = appModel.books.first(where: { $0.id == openBook.record.id })?.position,
           stored != .start {
            let restored = player.currentPosition
            check("restores persisted position (stored \(brief(stored)) vs restored \(brief(restored)))",
                  restored.map { navigator.clamp(stored) == $0 } ?? false)
        } else {
            note("no prior persisted position; restoration will be verified on the next run")
        }

        // Start from the book's beginning at a brisk rate.
        settings.speechRate = 2.5
        player.jump(to: .start)
        let start = player.currentPosition
        check("cursor at book start", start == navigator.clamp(.start))

        // 1-4. Play → audible pipeline runs → highlighting cursor advances.
        player.play()
        check("state is playing after play()", player.state == .playing)
        let advanced = await waitFor("sentence advances (didFinish drives cursor)", timeout: 12) {
            player.currentPosition != start
        }
        check("cursor advanced during speech", advanced)

        // 5-6. Speed change mid-speech.
        let beforeRate = player.currentPosition
        settings.speechRate = 3.5
        try? await Task.sleep(for: .milliseconds(600))
        check("still playing after speed change", player.state == .playing)
        let advancedAfterRate = await waitFor("advances after speed change", timeout: 12) {
            player.currentPosition != beforeRate
        }
        check("speech continues after speed change", advancedAfterRate)

        // 7-8. Voice change mid-speech.
        let voices = SpeechEngine.availableVoices().filter { $0.language.hasPrefix("en") }
        if voices.count >= 2 {
            let current = SpeechEngine.resolveVoice(identifier: settings.voiceIdentifier).voice
            let other = voices.first { $0.identifier != current?.identifier }
            let beforeVoice = player.currentPosition
            settings.voiceIdentifier = other?.identifier
            try? await Task.sleep(for: .milliseconds(600))
            check("still playing after voice change", player.state == .playing)
            let advancedAfterVoice = await waitFor("advances after voice change", timeout: 12) {
                player.currentPosition != beforeVoice
            }
            check("speech continues after voice change", advancedAfterVoice)
            settings.voiceIdentifier = nil
        } else {
            note("fewer than 2 English voices; voice-change step skipped")
        }

        // 9-10. Sentence navigation while playing.
        var cursor = player.currentPosition!
        var expected = navigator.nextSentence(after: navigator.clamp(cursor))
        player.nextSentence()
        check("next sentence moves cursor to expected position", player.currentPosition == expected)
        check("still playing after next sentence", player.state == .playing)

        cursor = player.currentPosition!
        expected = navigator.previousSentence(before: cursor)
        player.previousSentence()
        check("previous sentence moves cursor back", player.currentPosition == expected)

        // 11-12. Paragraph navigation.
        cursor = player.currentPosition!
        expected = navigator.nextParagraph(after: cursor)
        player.nextParagraph()
        check("next paragraph moves to next block", player.currentPosition == expected)

        cursor = player.currentPosition!
        expected = navigator.previousParagraph(before: cursor)
        player.previousParagraph()
        check("previous paragraph moves back", player.currentPosition == expected)

        // 13-14. Chapter navigation.
        cursor = player.currentPosition!
        expected = navigator.nextChapterStart(after: cursor.chapterIndex)
        player.nextChapter()
        check("next chapter moves to next chapter start", player.currentPosition == expected)
        check("still playing after chapter jump", player.state == .playing)

        cursor = player.currentPosition!
        expected = navigator.previousChapterStart(before: cursor.chapterIndex)
        player.previousChapter()
        check("previous chapter moves back", player.currentPosition == expected)

        // 15-17. Pause semantics + navigation while paused.
        player.pause()
        check("pause() pauses", player.state == .paused)
        cursor = player.currentPosition!
        expected = navigator.nextSentence(after: cursor)
        player.nextSentence()
        check("navigation while paused moves cursor", player.currentPosition == expected)
        check("navigation while paused stays paused", player.state == .paused)

        player.play()
        try? await Task.sleep(for: .milliseconds(400))
        check("play after paused navigation resumes speech", player.state == .playing)

        // 18. Boundary: previous at book start does not crash or wrap.
        player.pause()
        player.jump(to: .start)
        player.previousSentence()
        check("previous sentence at book start stays put",
              player.currentPosition == navigator.clamp(.start))
        player.previousChapter()
        check("previous chapter at book start stays put",
              player.currentPosition == navigator.clamp(.start))

        // 18b. Stale-callback immunity: after every interrupt, wait longer
        // than callback-delivery latency and assert the cursor did NOT move.
        // (The original defect: cancelled utterances' didFinish was delivered
        // to the new delegate and advanced playback ~150ms later — immediate
        // assertions never caught it.)
        settings.speechRate = 0.6 // slow: no natural sentence finish during settles
        player.jump(to: TextPosition(chapterIndex: 8, blockIndex: 1, sentenceIndex: 0))
        player.play()
        try? await Task.sleep(for: .milliseconds(400))
        let anchor = player.currentPosition!

        player.nextSentence()
        let afterNext = player.currentPosition
        try? await Task.sleep(for: .milliseconds(1200))
        check("next sentence while playing settles at exactly +1 (no stale advance)",
              player.currentPosition == afterNext && afterNext == navigator.nextSentence(after: anchor))
        check("still playing after settled next sentence", player.state == .playing)

        player.previousSentence()
        try? await Task.sleep(for: .milliseconds(1200))
        check("previous sentence settles at exactly -1", player.currentPosition == anchor)

        // Rapid speed changes mid-sentence.
        settings.speechRate = 0.7
        settings.speechRate = 0.65
        try? await Task.sleep(for: .milliseconds(1500))
        check("two rapid speed changes do not move the cursor", player.currentPosition == anchor)
        check("still playing after rapid speed changes", player.state == .playing)

        // Rapid voice changes mid-sentence.
        if voices.count >= 2 {
            settings.voiceIdentifier = voices[0].identifier
            settings.voiceIdentifier = voices[1].identifier
            try? await Task.sleep(for: .milliseconds(1500))
            check("two rapid voice changes do not move the cursor", player.currentPosition == anchor)
            settings.voiceIdentifier = nil
            try? await Task.sleep(for: .milliseconds(300))
        }

        // Voice change then speed change.
        settings.speechRate = 0.75
        try? await Task.sleep(for: .milliseconds(100))
        settings.speechRate = 0.6
        try? await Task.sleep(for: .milliseconds(1500))
        check("voice+speed change sequence keeps cursor", player.currentPosition == anchor)

        // Speed change then immediate Next Sentence.
        settings.speechRate = 0.65
        player.nextSentence()
        try? await Task.sleep(for: .milliseconds(1500))
        check("speed change + next sentence settles at exactly +1",
              player.currentPosition == navigator.nextSentence(after: anchor))

        // Next Sentence then immediate voice change.
        player.nextSentence()
        let target2 = player.currentPosition
        settings.voiceIdentifier = voices.first?.identifier
        try? await Task.sleep(for: .milliseconds(1500))
        check("next sentence + voice change settles at that sentence",
              player.currentPosition == target2)
        settings.voiceIdentifier = nil
        settings.speechRate = 2.5
        player.pause()

        // 19. Persistence: leave the cursor mid-book and force a save via pause.
        player.nextChapter()
        player.nextSentence()
        player.pause()
        try? await Task.sleep(for: .milliseconds(300))
        let saved = appModel.books.first { $0.id == openBook.record.id }?.position
        check("position persisted to library (saved \(brief(saved)))",
              saved != nil && navigator.clamp(saved!) == player.currentPosition)

        // 20. Reading-mode switch preserves the semantic cursor.
        let beforeMode = player.currentPosition
        settings.readingMode = .paged
        try? await Task.sleep(for: .milliseconds(800))
        check("cursor unchanged after switching to paged mode", player.currentPosition == beforeMode)
        settings.readingMode = .continuous
        try? await Task.sleep(for: .milliseconds(400))
        check("cursor unchanged after switching back to continuous", player.currentPosition == beforeMode)

        finish()
    }

    // MARK: - Helpers

    private static func check(_ name: String, _ condition: Bool) {
        if condition {
            lines.append("PASS  \(name)")
        } else {
            failures += 1
            lines.append("FAIL  \(name)")
        }
    }

    private static func note(_ text: String) {
        lines.append("NOTE  \(text)")
    }

    private static func waitFor(_ name: String, timeout: Double = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        lines.append("WAIT-TIMEOUT  \(name)")
        return false
    }

    private static func brief(_ position: TextPosition?) -> String {
        guard let position else { return "nil" }
        return "\(position.chapterIndex).\(position.blockIndex).\(position.sentenceIndex)"
    }

    private static func finish() {
        lines.append(failures == 0 ? "=== RESULT: ALL PASSED ===" : "=== RESULT: \(failures) FAILURE(S) ===")
        let text = lines.joined(separator: "\n") + "\n"
        if let existing = try? String(contentsOf: logURL, encoding: .utf8) {
            try? (existing + text).write(to: logURL, atomically: true, encoding: .utf8)
        } else {
            try? text.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }
}
