import AVFoundation
import EPUBCore
import Foundation
import MediaPlayer
import Observation

enum PlaybackState: Equatable {
    case stopped
    case playing
    case paused
}

enum SleepTimerOption: Hashable, Identifiable {
    case minutes(Int)
    case endOfChapter
    var id: Self { self }

    var label: String {
        switch self {
        case .minutes(let m): "\(m) minutes"
        case .endOfChapter: "End of chapter"
        }
    }

    static let all: [SleepTimerOption] = [
        .minutes(5), .minutes(10), .minutes(15), .minutes(30), .minutes(45), .minutes(60), .endOfChapter,
    ]
}

/// One speakable unit: a sentence with its durable position and prepared text.
struct SpeechItem {
    var position: TextPosition
    var speechText: String
}

/// The playback engine: explicit state machine, sentence queue for the current
/// chapter, navigation, persistence, and macOS media integration.
@Observable
final class PlayerModel {
    private(set) var state: PlaybackState = .stopped
    /// Position of the sentence currently being spoken (or where playback would
    /// begin). Views highlight and scroll based on this.
    private(set) var currentPosition: TextPosition?
    private(set) var sleepTimerActive: SleepTimerOption?

    /// Bumped when the user jumps somewhere (chapter/TOC/search/bookmark), so
    /// the reader scrolls even if the position's block is unchanged.
    private(set) var scrollRequestID = 0

    private let engine = SpeechEngine()
    private let preprocessor = SpeechPreprocessor()

    private weak var appModel: AppModel?
    private var openBook: OpenBook?
    private var settings: AppSettings?

    /// Sentence queue for the current chapter.
    private var chapterItems: [SpeechItem] = []
    private var chapterItemIndex = 0
    private var queueChapterIndex = -1
    /// Token matching the utterance currently in flight.
    private var speakToken = 0

    private var sleepTask: Task<Void, Never>?
    private var stopAtChapterEnd = false
    private var lastSavedPositionDate = Date.distantPast
    /// Cumulative sentence counts per chapter, for progress computation.
    private var cumulativeSentences: [Int] = []
    private var totalSentences = 0

    var isPlaying: Bool { state == .playing }

    // MARK: - Session lifecycle

    func startSession(appModel: AppModel, openBook: OpenBook, settings: AppSettings) {
        self.appModel = appModel
        self.openBook = openBook
        self.settings = settings

        cumulativeSentences = []
        var running = 0
        for chapter in openBook.parsed.chapters {
            cumulativeSentences.append(running)
            running += chapter.sentenceCount
        }
        totalSentences = max(running, 1)

        var position = openBook.record.position ?? .start
        if !isValid(position: position, in: openBook.parsed) {
            position = recover(position: position, in: openBook.parsed)
        }
        currentPosition = position
        buildQueue(forChapter: position.chapterIndex)
        chapterItemIndex = nearestItemIndex(for: position)

        engine.onUtteranceFinished = { [weak self] token in
            self?.utteranceFinished(token: token)
        }
        configureRemoteCommands()

        // Voice fallback notice (unobtrusive, once per session).
        let (_, didFallBack) = SpeechEngine.resolveVoice(identifier: settings.voiceIdentifier)
        if didFallBack {
            appModel.notice = "The previously selected voice is unavailable. Using the system default voice instead."
            settings.voiceIdentifier = nil
        }
    }

    func endSession() {
        stop()
        savePosition(force: true)
        clearRemoteCommands()
        appModel = nil
        openBook = nil
        chapterItems = []
        queueChapterIndex = -1
        currentPosition = nil
    }

    // MARK: - Transport

    func togglePlayPause() {
        switch state {
        case .playing: pause()
        case .paused, .stopped: play()
        }
    }

    func play() {
        guard state != .playing else { return }
        if state == .paused, engine.resume() {
            state = .playing
            updateNowPlaying()
            return
        }
        speakCurrentItem()
    }

    func pause() {
        guard state == .playing else { return }
        engine.pause()
        state = .paused
        savePosition(force: true)
        updateNowPlaying()
    }

    func stop() {
        engine.stop()
        speakToken += 1
        state = .stopped
        cancelSleepTimer()
        savePosition(force: true)
    }

    // MARK: - Navigation

    func nextSentence() { step(by: 1) }
    func previousSentence() { step(by: -1) }

    func nextParagraph() {
        guard let position = currentPosition else { return }
        jump(to: positionForParagraphStep(from: position, forward: true))
    }

    func previousParagraph() {
        guard let position = currentPosition else { return }
        jump(to: positionForParagraphStep(from: position, forward: false))
    }

    func nextChapter() {
        guard let book = openBook, let position = currentPosition,
              position.chapterIndex + 1 < book.parsed.chapters.count else { return }
        jump(to: firstPosition(inChapter: position.chapterIndex + 1))
    }

    func previousChapter() {
        guard let position = currentPosition, position.chapterIndex > 0 else { return }
        jump(to: firstPosition(inChapter: position.chapterIndex - 1))
    }

    func jumpToChapter(_ index: Int, fragment: String? = nil) {
        guard let book = openBook, book.parsed.chapters.indices.contains(index) else { return }
        var target = firstPosition(inChapter: index)
        if let fragment {
            let blocks = book.parsed.chapters[index].blocks
            if let blockIndex = blocks.firstIndex(where: { $0.anchorIDs.contains(fragment) }) {
                target = TextPosition(chapterIndex: index, blockIndex: blockIndex, sentenceIndex: 0)
            }
        }
        jump(to: target)
    }

    /// Reposition (from a tap, search result, or bookmark). Keeps playing if
    /// currently playing; otherwise just moves the position marker.
    func jump(to position: TextPosition) {
        guard let book = openBook, isValid(position: position, in: book.parsed) else { return }
        let wasPlaying = state == .playing
        engine.stop()
        speakToken += 1
        currentPosition = enrich(position)
        buildQueue(forChapter: position.chapterIndex)
        chapterItemIndex = nearestItemIndex(for: position)
        scrollRequestID += 1
        savePosition()
        if wasPlaying {
            speakCurrentItem()
        } else if state == .paused {
            state = .stopped
        }
        updateNowPlaying()
    }

    /// Returns to the sentence currently loaded in the player (for the
    /// "return to playback location" affordance).
    func revealCurrentPosition() {
        scrollRequestID += 1
    }

    private func step(by delta: Int) {
        guard openBook != nil else { return }
        let target = chapterItemIndex + delta
        if target < 0 {
            // Cross into the previous chapter's last sentence.
            guard let position = currentPosition, position.chapterIndex > 0 else { return }
            let previousChapter = position.chapterIndex - 1
            buildQueue(forChapter: previousChapter)
            chapterItemIndex = max(chapterItems.count - 1, 0)
            afterStep()
            return
        }
        if target >= chapterItems.count {
            guard let position = currentPosition, let book = openBook,
                  position.chapterIndex + 1 < book.parsed.chapters.count else { return }
            buildQueue(forChapter: position.chapterIndex + 1)
            chapterItemIndex = 0
            afterStep()
            return
        }
        chapterItemIndex = target
        afterStep()
    }

    private func afterStep() {
        let wasPlaying = state == .playing
        engine.stop()
        speakToken += 1
        currentPosition = chapterItems.indices.contains(chapterItemIndex)
            ? chapterItems[chapterItemIndex].position
            : currentPosition
        savePosition()
        if wasPlaying {
            speakCurrentItem()
        } else if state == .paused {
            state = .stopped
        }
        updateNowPlaying()
    }

    private func positionForParagraphStep(from position: TextPosition, forward: Bool) -> TextPosition {
        guard let book = openBook else { return position }
        let chapters = book.parsed.chapters
        var chapterIndex = position.chapterIndex
        var blockIndex = position.blockIndex

        func blockHasSentences(_ c: Int, _ b: Int) -> Bool {
            chapters.indices.contains(c) && chapters[c].blocks.indices.contains(b)
                && !chapters[c].blocks[b].sentences.isEmpty
        }

        repeat {
            if forward {
                blockIndex += 1
                if blockIndex >= chapters[chapterIndex].blocks.count {
                    guard chapterIndex + 1 < chapters.count else { return position }
                    chapterIndex += 1
                    blockIndex = 0
                }
            } else {
                blockIndex -= 1
                if blockIndex < 0 {
                    guard chapterIndex > 0 else { return position }
                    chapterIndex -= 1
                    blockIndex = max(chapters[chapterIndex].blocks.count - 1, 0)
                }
            }
        } while !blockHasSentences(chapterIndex, blockIndex)

        return TextPosition(chapterIndex: chapterIndex, blockIndex: blockIndex, sentenceIndex: 0)
    }

    // MARK: - Speaking

    private func speakCurrentItem() {
        guard let settings else { return }
        // Skip over items with nothing speakable.
        while chapterItems.indices.contains(chapterItemIndex),
              chapterItems[chapterItemIndex].speechText.isEmpty {
            chapterItemIndex += 1
        }
        guard chapterItems.indices.contains(chapterItemIndex) else {
            advanceChapterOrStop()
            return
        }
        let item = chapterItems[chapterItemIndex]
        currentPosition = item.position
        state = .playing
        speakToken += 1
        let (voice, _) = SpeechEngine.resolveVoice(identifier: settings.voiceIdentifier)
        engine.speak(item.speechText, voice: voice, rateMultiplier: settings.speechRate, token: speakToken)
        savePosition()
        updateNowPlaying()
    }

    private func utteranceFinished(token: Int) {
        guard token == speakToken, state == .playing else { return }
        chapterItemIndex += 1
        if chapterItemIndex >= chapterItems.count {
            advanceChapterOrStop()
        } else {
            speakCurrentItem()
        }
    }

    private func advanceChapterOrStop() {
        guard let book = openBook, let settings, let position = currentPosition else {
            state = .stopped
            return
        }
        let nextChapter = queueChapterIndex + 1
        if stopAtChapterEnd {
            stopAtChapterEnd = false
            sleepTimerActive = nil
            state = .stopped
            savePosition(force: true)
            return
        }
        guard settings.autoContinueChapters, nextChapter < book.parsed.chapters.count else {
            state = .stopped
            savePosition(force: true)
            _ = position
            return
        }
        buildQueue(forChapter: nextChapter)
        chapterItemIndex = 0
        speakCurrentItem()
    }

    // MARK: - Queue

    /// Rebuilds the sentence queue for a chapter using current skip settings
    /// and pronunciation rules. Call after settings change, too.
    func buildQueue(forChapter chapterIndex: Int) {
        guard let book = openBook, let settings, let appModel,
              book.parsed.chapters.indices.contains(chapterIndex) else { return }
        let chapter = book.parsed.chapters[chapterIndex]
        let rules = appModel.effectiveRules(for: book.record)
        let skip = settings.skipSettings

        var items: [SpeechItem] = []
        for (blockIndex, block) in chapter.blocks.enumerated() {
            let blockSkipped = preprocessor.shouldSkipBlock(block, settings: skip)
            for (sentenceIndex, sentence) in block.sentences.enumerated() {
                let position = TextPosition(
                    chapterIndex: chapterIndex,
                    blockIndex: blockIndex,
                    sentenceIndex: sentenceIndex,
                    chapterHref: chapter.href,
                    sentencePrefix: String(sentence.text.prefix(48))
                )
                let speech = blockSkipped ? nil : preprocessor.speechText(
                    for: sentence, in: block, settings: skip, pronunciationRules: rules
                )
                items.append(SpeechItem(position: position, speechText: speech ?? ""))
            }
        }
        chapterItems = items
        queueChapterIndex = chapterIndex
    }

    /// Rebuild after skip settings / pronunciation changes, preserving position.
    func rebuildCurrentQueue() {
        guard let position = currentPosition else { return }
        let wasPlaying = state == .playing
        if wasPlaying {
            engine.stop()
            speakToken += 1
        }
        buildQueue(forChapter: position.chapterIndex)
        chapterItemIndex = nearestItemIndex(for: position)
        if wasPlaying {
            speakCurrentItem()
        }
    }

    /// Restart the current sentence with new voice/rate settings.
    func applyVoiceOrRateChange() {
        guard state == .playing else { return }
        speakCurrentItem()
    }

    private func nearestItemIndex(for position: TextPosition) -> Int {
        if let exact = chapterItems.firstIndex(where: {
            $0.position.blockIndex == position.blockIndex && $0.position.sentenceIndex == position.sentenceIndex
        }) {
            return exact
        }
        // Fall back to the first sentence at or after the block.
        return chapterItems.firstIndex { $0.position.blockIndex >= position.blockIndex } ?? 0
    }

    // MARK: - Position persistence

    private func enrich(_ position: TextPosition) -> TextPosition {
        guard let book = openBook else { return position }
        var position = position
        let chapters = book.parsed.chapters
        if chapters.indices.contains(position.chapterIndex) {
            position.chapterHref = chapters[position.chapterIndex].href
            let blocks = chapters[position.chapterIndex].blocks
            if blocks.indices.contains(position.blockIndex),
               blocks[position.blockIndex].sentences.indices.contains(position.sentenceIndex) {
                position.sentencePrefix = String(blocks[position.blockIndex].sentences[position.sentenceIndex].text.prefix(48))
            }
        }
        return position
    }

    private func isValid(position: TextPosition, in book: ParsedBook) -> Bool {
        book.chapters.indices.contains(position.chapterIndex)
            && book.chapters[position.chapterIndex].blocks.indices.contains(position.blockIndex)
    }

    /// Best-effort recovery when stored indices no longer resolve
    /// (e.g. after a parser change): find the chapter by href, else start over.
    private func recover(position: TextPosition, in book: ParsedBook) -> TextPosition {
        if let href = position.chapterHref,
           let chapter = book.chapters.first(where: { $0.href == href }) {
            if let prefix = position.sentencePrefix {
                for (blockIndex, block) in chapter.blocks.enumerated() {
                    for (sentenceIndex, sentence) in block.sentences.enumerated()
                    where sentence.text.hasPrefix(prefix) {
                        return TextPosition(chapterIndex: chapter.index, blockIndex: blockIndex, sentenceIndex: sentenceIndex)
                    }
                }
            }
            return TextPosition(chapterIndex: chapter.index, blockIndex: 0, sentenceIndex: 0)
        }
        return .start
    }

    private func firstPosition(inChapter index: Int) -> TextPosition {
        guard let book = openBook, book.parsed.chapters.indices.contains(index) else { return .start }
        let blocks = book.parsed.chapters[index].blocks
        let blockIndex = blocks.firstIndex { !$0.sentences.isEmpty } ?? 0
        return TextPosition(chapterIndex: index, blockIndex: blockIndex, sentenceIndex: 0)
    }

    var progress: Double {
        guard let position = currentPosition,
              cumulativeSentences.indices.contains(position.chapterIndex),
              let book = openBook
        else { return 0 }
        let chapter = book.parsed.chapters[position.chapterIndex]
        var within = 0
        for (blockIndex, block) in chapter.blocks.enumerated() {
            if blockIndex < position.blockIndex {
                within += block.sentences.count
            } else if blockIndex == position.blockIndex {
                within += min(position.sentenceIndex, max(block.sentences.count - 1, 0))
            }
        }
        return Double(cumulativeSentences[position.chapterIndex] + within) / Double(totalSentences)
    }

    /// Saves at most every few seconds unless forced (pause/stop/quit).
    private func savePosition(force: Bool = false) {
        guard let appModel, let book = openBook, let position = currentPosition else { return }
        if !force, Date.now.timeIntervalSince(lastSavedPositionDate) < 3 { return }
        lastSavedPositionDate = .now
        appModel.savePosition(enrich(position), progress: progress, for: book.record.id)
    }

    // MARK: - Bookmarks

    /// Adds a bookmark at the given position (default: current playback position).
    func addBookmark(at position: TextPosition? = nil, note: String = "") {
        guard let appModel, let book = openBook else { return }
        let target = position ?? currentPosition ?? .start
        let chapters = book.parsed.chapters
        var chapterTitle = ""
        var excerpt = ""
        if chapters.indices.contains(target.chapterIndex) {
            let chapter = chapters[target.chapterIndex]
            chapterTitle = chapter.title
            if chapter.blocks.indices.contains(target.blockIndex) {
                let block = chapter.blocks[target.blockIndex]
                if block.sentences.indices.contains(target.sentenceIndex) {
                    excerpt = String(block.sentences[target.sentenceIndex].text.prefix(120))
                } else {
                    excerpt = String(block.text.prefix(120))
                }
            }
        }
        appModel.addBookmark(Bookmark(
            bookID: book.record.id,
            position: enrich(target),
            chapterTitle: chapterTitle,
            excerpt: excerpt,
            note: note
        ))
    }

    // MARK: - Sleep timer

    func setSleepTimer(_ option: SleepTimerOption?) {
        sleepTask?.cancel()
        sleepTask = nil
        stopAtChapterEnd = false
        sleepTimerActive = option
        guard let option else { return }
        switch option {
        case .minutes(let minutes):
            sleepTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled else { return }
                self?.sleepTimerFired()
            }
        case .endOfChapter:
            stopAtChapterEnd = true
        }
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        stopAtChapterEnd = false
        sleepTimerActive = nil
    }

    private func sleepTimerFired() {
        sleepTimerActive = nil
        if state == .playing {
            pause()
        }
    }

    // MARK: - macOS media integration (best effort; app never depends on it)

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            self?.play()
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.pause()
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.togglePlayPause()
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.nextParagraph()
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.previousParagraph()
            return .success
        }
    }

    private func clearRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func updateNowPlaying() {
        guard let book = openBook, let position = currentPosition else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: book.record.title,
            MPMediaItemPropertyArtist: book.record.author,
            MPNowPlayingInfoPropertyPlaybackRate: state == .playing ? 1.0 : 0.0,
        ]
        if book.parsed.chapters.indices.contains(position.chapterIndex) {
            info[MPMediaItemPropertyAlbumTitle] = book.parsed.chapters[position.chapterIndex].title
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = state == .playing ? .playing : .paused
    }
}
