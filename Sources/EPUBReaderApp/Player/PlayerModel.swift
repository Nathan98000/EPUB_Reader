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

/// The playback engine, rebuilt around one authoritative semantic cursor.
///
/// Every mutation — transport, navigation, sentence taps, TOC selection,
/// search jumps, bookmarks, settings changes, and chapter transitions —
/// funnels through `apply(cursor:transport:)`, which atomically updates the
/// cursor, the speech queue index, the synthesizer, and persistence.
/// Highlighting and scroll-following are pure functions of `currentPosition`
/// and `state`. See docs/PLAYBACK-ROOT-CAUSES.md for why this shape.
@Observable
final class PlayerModel {
    private(set) var state: PlaybackState = .stopped
    /// The authoritative cursor: the sentence being spoken, or where playback
    /// would begin.
    private(set) var currentPosition: TextPosition?
    private(set) var sleepTimerActive: SleepTimerOption?

    /// Bumped when the user explicitly jumps (TOC/search/bookmark/reveal), so
    /// the reader scrolls even when Follow Narration is off.
    private(set) var scrollRequestID = 0

    private let engine = SpeechEngine()
    private let queueBuilder = SpeechQueueBuilder()

    private weak var appModel: AppModel?
    private var openBook: OpenBook?
    private var settings: AppSettings?
    private var navigator: BookNavigator?

    /// Speech queue for the cursor's chapter (1 item per visible sentence).
    private var chapterItems: [SpeechItem] = []
    private var queueChapterIndex = -1
    /// Session ID of the utterance in flight; nil when nothing is speaking.
    private var inFlightSessionID: Int?
    /// True when the engine holds a paused utterance that can resume in place.
    private var hasResumableUtterance = false

    private var sleepTask: Task<Void, Never>?
    private var stopAtChapterEnd = false
    private var lastSavedPositionDate = Date.distantPast
    private var cumulativeSentences: [Int] = []
    private var totalSentences = 1

    var isPlaying: Bool { state == .playing }

    // MARK: - Session lifecycle

    func startSession(appModel: AppModel, openBook: OpenBook, settings: AppSettings) {
        self.appModel = appModel
        self.openBook = openBook
        self.settings = settings
        let navigator = BookNavigator(book: openBook.parsed)
        self.navigator = navigator

        cumulativeSentences = []
        var running = 0
        for chapter in openBook.parsed.chapters {
            cumulativeSentences.append(running)
            running += chapter.sentenceCount
        }
        totalSentences = max(running, 1)

        var position = openBook.record.position ?? .start
        if !navigator.isValid(position) {
            position = recover(position: position, in: openBook.parsed, navigator: navigator)
        }

        engine.onUtteranceFinished = { [weak self] sessionID in
            self?.utteranceFinished(sessionID: sessionID)
        }
        engine.utteranceVolume = CommandLine.arguments.contains("--silent-tts") ? 0.0 : 1.0
        configureRemoteCommands()

        apply(cursor: position, transport: .stay)

        // Voice fallback notice (once per session, unobtrusive).
        let (_, didFallBack) = SpeechEngine.resolveVoice(identifier: settings.voiceIdentifier)
        if didFallBack {
            appModel.notice = "The previously selected voice is unavailable. Using the system default voice instead."
            settings.voiceIdentifier = nil
        }
    }

    func endSession() {
        engine.stop()
        inFlightSessionID = nil
        hasResumableUtterance = false
        state = .stopped
        cancelSleepTimer()
        savePosition(force: true)
        clearRemoteCommands()
        appModel = nil
        openBook = nil
        navigator = nil
        chapterItems = []
        queueChapterIndex = -1
        currentPosition = nil
    }

    // MARK: - The single mutation funnel

    /// What should happen to playback when the cursor moves.
    enum Transport {
        /// Keep the current mode: playing stays playing (restarting speech at
        /// the new cursor), paused stays paused (cursor moves silently),
        /// stopped stays stopped.
        case stay
        /// Begin/continue playing from the new cursor.
        case play
        /// Stop speaking; cursor moves; state becomes paused-at-cursor.
        case pause
    }

    /// The only place the cursor, queue, engine, and persistence change together.
    private func apply(cursor: TextPosition, transport: Transport, isUserJump: Bool = false) {
        guard let navigator, let openBook else { return }
        let target = navigator.clamp(cursor)

        // 1. Cursor + queue.
        currentPosition = target
        rebuildQueueIfNeeded(forChapter: target.chapterIndex)

        // 2. Engine + state.
        let desired: PlaybackState = switch transport {
        case .stay: state == .playing ? .playing : (state == .paused ? .paused : .stopped)
        case .play: .playing
        case .pause: .paused
        }

        switch desired {
        case .playing:
            speakCursor()
        case .paused, .stopped:
            // Any in-flight utterance no longer matches the cursor; a paused
            // utterance can only resume if the cursor didn't move.
            if inFlightSessionID != nil || hasResumableUtterance {
                engine.stop()
                inFlightSessionID = nil
                hasResumableUtterance = false
            }
            state = desired
        }

        // 3. Persistence + UI signals.
        savePosition(force: isUserJump)
        if isUserJump {
            scrollRequestID += 1
        }
        updateNowPlaying()
        _ = openBook
    }

    // MARK: - Transport controls

    func togglePlayPause() {
        switch state {
        case .playing: pause()
        case .paused, .stopped: play()
        }
    }

    func play() {
        guard state != .playing else { return }
        // Resume in place when the paused utterance still matches the cursor.
        if state == .paused, hasResumableUtterance, engine.resume() {
            state = .playing
            updateNowPlaying()
            return
        }
        hasResumableUtterance = false
        guard let position = currentPosition else { return }
        apply(cursor: position, transport: .play)
    }

    func pause() {
        guard state == .playing else { return }
        engine.pause()
        hasResumableUtterance = true
        state = .paused
        savePosition(force: true)
        updateNowPlaying()
    }

    func stop() {
        guard let position = currentPosition else { return }
        cancelSleepTimer()
        apply(cursor: position, transport: .pause)
    }

    // MARK: - Navigation (all boundary-safe via BookNavigator)

    func nextSentence() {
        move { $0.nextSentence(after: $1) }
    }

    func previousSentence() {
        move { $0.previousSentence(before: $1) }
    }

    func nextParagraph() {
        move { $0.nextParagraph(after: $1) }
    }

    func previousParagraph() {
        move { $0.previousParagraph(before: $1) }
    }

    func nextChapter() {
        move { $0.nextChapterStart(after: $1.chapterIndex) }
    }

    func previousChapter() {
        move { $0.previousChapterStart(before: $1.chapterIndex) }
    }

    private func move(_ destination: (BookNavigator, TextPosition) -> TextPosition?) {
        guard let navigator, let position = currentPosition else { return }
        guard let target = destination(navigator, navigator.clamp(position)) else { return }
        apply(cursor: target, transport: .stay, isUserJump: true)
    }

    func jumpToChapter(_ index: Int, fragment: String? = nil) {
        guard let navigator, let book = openBook else { return }
        var target = navigator.chapterStart(index)
        if let fragment, book.parsed.chapters.indices.contains(index) {
            let blocks = book.parsed.chapters[index].blocks
            if let blockIndex = blocks.firstIndex(where: { $0.anchorIDs.contains(fragment) }) {
                target = TextPosition(chapterIndex: index, blockIndex: blockIndex, sentenceIndex: 0)
            }
        }
        guard let target else { return }
        apply(cursor: target, transport: .stay, isUserJump: true)
    }

    /// Reposition from a sentence tap, search result, or bookmark.
    func jump(to position: TextPosition) {
        apply(cursor: position, transport: .stay, isUserJump: true)
    }

    /// Reposition and start playing ("Read From Here").
    func playFrom(_ position: TextPosition) {
        apply(cursor: position, transport: .play, isUserJump: true)
    }

    /// Scroll the reader back to the cursor without changing anything.
    func revealCurrentPosition() {
        scrollRequestID += 1
    }

    // MARK: - Settings reactions

    /// Voice or rate changed. Safe in every state: playing restarts the
    /// current sentence with the new parameters; paused discards the stale
    /// utterance but stays paused at the cursor; stopped does nothing.
    func voiceOrRateDidChange() {
        guard let position = currentPosition else { return }
        switch state {
        case .playing:
            apply(cursor: position, transport: .play)
        case .paused:
            apply(cursor: position, transport: .pause)
        case .stopped:
            break
        }
    }

    /// Skip settings or pronunciation rules changed: rebuild the queue with
    /// the same cursor.
    func speechContentDidChange() {
        guard let position = currentPosition else { return }
        queueChapterIndex = -1 // force rebuild
        apply(cursor: position, transport: .stay)
    }

    // MARK: - Speaking

    /// Speaks the sentence at the cursor, skipping forward over unspeakable
    /// items. Ends the chapter (transition/stop) when nothing speakable remains.
    private func speakCursor() {
        guard let settings, let position = currentPosition else { return }
        guard let startIndex = queueBuilder.itemIndex(for: position, in: chapterItems),
              let speakableIndex = queueBuilder.firstSpeakableIndex(from: startIndex, in: chapterItems)
        else {
            advancePastChapterEnd()
            return
        }
        let item = chapterItems[speakableIndex]
        currentPosition = item.position
        state = .playing
        hasResumableUtterance = false
        let (voice, _) = SpeechEngine.resolveVoice(identifier: settings.voiceIdentifier)
        inFlightSessionID = engine.speak(item.speechText, voice: voice, rateMultiplier: settings.speechRate)
        savePosition()
        updateNowPlaying()
    }

    private func utteranceFinished(sessionID: Int) {
        guard sessionID == inFlightSessionID else { return }
        inFlightSessionID = nil
        guard state == .playing, let navigator, let position = currentPosition else { return }
        if let next = navigator.nextSentence(after: position) {
            if next.chapterIndex != position.chapterIndex {
                advancePastChapterEnd()
            } else {
                apply(cursor: next, transport: .play)
            }
        } else {
            // End of book.
            state = .stopped
            savePosition(force: true)
            updateNowPlaying()
        }
    }

    private func advancePastChapterEnd() {
        guard let navigator, let settings, let position = currentPosition else {
            state = .stopped
            return
        }
        if stopAtChapterEnd {
            stopAtChapterEnd = false
            sleepTimerActive = nil
            apply(cursor: position, transport: .pause)
            return
        }
        guard settings.autoContinueChapters,
              let next = navigator.nextChapterStart(after: position.chapterIndex)
        else {
            apply(cursor: position, transport: .pause)
            return
        }
        apply(cursor: next, transport: .play)
    }

    // MARK: - Queue

    private func rebuildQueueIfNeeded(forChapter chapterIndex: Int) {
        guard queueChapterIndex != chapterIndex else { return }
        guard let book = openBook, let settings, let appModel,
              book.parsed.chapters.indices.contains(chapterIndex) else { return }
        chapterItems = queueBuilder.buildItems(
            for: book.parsed.chapters[chapterIndex],
            settings: settings.skipSettings,
            pronunciationRules: appModel.effectiveRules(for: book.record)
        )
        queueChapterIndex = chapterIndex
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

    /// Best-effort recovery when stored indices no longer resolve.
    private func recover(position: TextPosition, in book: ParsedBook, navigator: BookNavigator) -> TextPosition {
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
            return navigator.chapterStart(chapter.index) ?? .start
        }
        return navigator.clamp(position)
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

    private func savePosition(force: Bool = false) {
        guard let appModel, let book = openBook, let position = currentPosition else { return }
        if !force, Date.now.timeIntervalSince(lastSavedPositionDate) < 3 { return }
        lastSavedPositionDate = .now
        appModel.savePosition(enrich(position), progress: progress, for: book.record.id)
    }

    // MARK: - Bookmarks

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

    // MARK: - macOS media integration (best effort)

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
