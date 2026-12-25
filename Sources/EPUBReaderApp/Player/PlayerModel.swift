import AVFoundation
import EPUBCore
import Foundation
import MediaPlayer
import Observation
import os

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

/// Thin adapter between the UI, the pure `PlaybackReducer` state machine
/// (EPUBCore, unit-tested), and the AVSpeechSynthesizer engine.
///
/// All intent — transport, navigation, taps, TOC/search/bookmark jumps,
/// settings changes, and utterance completions — becomes a reducer `Event`;
/// the reducer owns the authoritative cursor + playback generation and
/// returns the engine `Effect` to perform. This class only:
///   - resolves navigation targets to *speakable* positions (via
///     BookNavigator + SpeechQueueBuilder),
///   - applies chapter-transition policies (auto-continue, sleep timer),
///   - executes effects on the engine,
///   - mirrors the snapshot into observable UI state,
///   - persists positions and updates Now Playing.
@Observable
final class PlayerModel {
    private(set) var state: PlaybackState = .stopped
    /// The authoritative cursor (mirrors the reducer snapshot).
    private(set) var currentPosition: TextPosition?
    private(set) var sleepTimerActive: SleepTimerOption?

    /// Bumped when the user explicitly jumps, so the reader scrolls/pages
    /// even when Auto-Advance is off.
    private(set) var scrollRequestID = 0

    private let engine = SpeechEngine()
    private let reducer = PlaybackReducer()
    private var snapshot = PlaybackReducer.Snapshot()
    private let queueBuilder = SpeechQueueBuilder()

    private weak var appModel: AppModel?
    private var openBook: OpenBook?
    private var settings: AppSettings?
    private var navigator: BookNavigator?
    private var tocResolver: TOCResolver?

    /// Speech queue for the cursor's chapter (1 item per visible sentence).
    private var chapterItems: [SpeechItem] = []
    private var queueChapterIndex = -1

    private var sleepTask: Task<Void, Never>?
    private var stopAtChapterEnd = false
    private var rateDebounceTask: Task<Void, Never>?
    private var lastSavedPositionDate = Date.distantPast
    private var progressCalculator: ProgressCalculator?

    private static let log = Logger(subsystem: "org.epubreader.app", category: "playback")

    var isPlaying: Bool { state == .playing }

    // MARK: - Session lifecycle

    func startSession(appModel: AppModel, openBook: OpenBook, settings: AppSettings) {
        endSession()
        self.appModel = appModel
        self.openBook = openBook
        self.settings = settings
        let navigator = BookNavigator(book: openBook.parsed)
        self.navigator = navigator
        tocResolver = TOCResolver(book: openBook.parsed)

        progressCalculator = ProgressCalculator(chapters: openBook.parsed.chapters)

        var position = openBook.record.position ?? .start
        if !navigator.isValid(position) {
            position = recover(position: position, in: openBook.parsed, navigator: navigator)
        }
        position = navigator.clamp(position)

        engine.onUtteranceFinished = { [weak self] generation in
            self?.utteranceFinished(generation: generation)
        }
        engine.utteranceVolume = CommandLine.arguments.contains("--silent-tts") ? 0.0 : 1.0
        configureRemoteCommands()

        snapshot = PlaybackReducer.Snapshot()
        snapshot.cursor = position
        state = .stopped
        currentPosition = position
        rebuildQueueIfNeeded(forChapter: position.chapterIndex)
        Self.log.info("session start at \(self.describe(position))")
        savePosition(force: true)
        updateNowPlaying()

        // Voice fallback notice (once per session, unobtrusive).
        let (_, didFallBack) = SpeechEngine.resolveVoice(identifier: settings.voiceIdentifier)
        if didFallBack {
            appModel.notice = "The previously selected voice is unavailable. Using the system default voice instead."
            settings.voiceIdentifier = nil
        }
    }

    /// Ends the session, saving its position. Pass a book ID to end it only
    /// if that book is still the one being played.
    func endSession(for bookID: UUID? = nil) {
        guard let current = openBook, bookID == nil || bookID == current.record.id else { return }
        engine.stop()
        rateDebounceTask?.cancel()
        cancelSleepTimer()
        savePosition(force: true)
        clearRemoteCommands()
        Self.log.info("session end")
        snapshot = PlaybackReducer.Snapshot()
        state = .stopped
        appModel = nil
        openBook = nil
        navigator = nil
        tocResolver = nil
        chapterItems = []
        queueChapterIndex = -1
        currentPosition = nil
    }

    // MARK: - Event dispatch (single funnel)

    private func dispatch(_ event: PlaybackReducer.Event, isUserJump: Bool = false) {
        let (next, effect) = reducer.reduce(snapshot, event)
        Self.log.debug("event=\(String(describing: event), privacy: .public) gen=\(next.generation) state=\(next.state.rawValue, privacy: .public) cursor=\(self.describe(next.cursor), privacy: .public)")
        snapshot = next
        state = switch next.state {
        case .stopped: .stopped
        case .playing: .playing
        case .paused: .paused
        }
        currentPosition = next.cursor
        if let cursor = next.cursor {
            rebuildQueueIfNeeded(forChapter: cursor.chapterIndex)
        }
        perform(effect)
        savePosition(force: isUserJump || state != .playing)
        if isUserJump {
            scrollRequestID += 1
        }
        updateNowPlaying()
    }

    private func perform(_ effect: PlaybackReducer.Effect) {
        switch effect {
        case .speak(let position, let generation):
            guard let settings else { return }
            guard let text = speechText(at: position), !text.isEmpty else {
                // Should not happen (targets are pre-resolved to speakable
                // positions), but never leave the machine playing silence.
                Self.log.error("no speech text at \(self.describe(position)); stopping")
                dispatch(.stop)
                return
            }
            let (voice, _) = SpeechEngine.resolveVoice(identifier: settings.voiceIdentifier)
            engine.speak(text, voice: voice, rateMultiplier: settings.speechRate, generation: generation)
        case .resumeEngine:
            if !engine.resume() {
                dispatch(.resumeFailed)
            }
        case .pauseEngine:
            engine.pause()
        case .stopEngine:
            engine.stop()
        case .none:
            break
        }
    }

    private func utteranceFinished(generation: Int) {
        // Resolve what comes next (chapter policies included) and let the
        // reducer decide whether this generation may advance at all.
        guard generation == snapshot.generation else {
            Self.log.debug("stale finish gen=\(generation) (active \(self.snapshot.generation)) ignored")
            return
        }
        dispatch(.utteranceFinished(generation: generation, next: resolveAdvanceTarget()))
    }

    /// Next speakable position after the cursor, honoring chapter-end
    /// policies (sleep timer end-of-chapter, auto-continue).
    private func resolveAdvanceTarget() -> TextPosition? {
        guard let navigator, let settings, let cursor = snapshot.cursor else { return nil }
        guard let next = firstSpeakable(atOrAfter: navigator.nextSentence(after: cursor)) else {
            return nil // end of book
        }
        if next.chapterIndex != cursor.chapterIndex {
            if stopAtChapterEnd {
                stopAtChapterEnd = false
                sleepTimerActive = nil
                Self.log.info("sleep timer: end of chapter reached")
                return nil
            }
            if !settings.autoContinueChapters {
                return nil
            }
        }
        return next
    }

    // MARK: - Transport controls

    func togglePlayPause() {
        switch state {
        case .playing: pause()
        case .paused, .stopped: play()
        }
    }

    func play() {
        // Ensure the cursor is on a speakable sentence before starting.
        if let cursor = snapshot.cursor, speechText(at: cursor) == nil,
           let target = firstSpeakable(atOrAfter: cursor) {
            dispatch(.navigate(to: target))
        }
        dispatch(.play)
    }

    func pause() {
        dispatch(.pause)
    }

    func stop() {
        cancelSleepTimer()
        dispatch(.stop)
    }

    // MARK: - Navigation (boundary-safe, over speakable sentences)

    func nextSentence() {
        guard let navigator, let cursor = validCursor() else { return }
        guard let target = firstSpeakable(atOrAfter: navigator.nextSentence(after: cursor)) else { return }
        Self.log.info("nav nextSentence -> \(self.describe(target))")
        dispatch(.navigate(to: target), isUserJump: true)
    }

    func previousSentence() {
        guard let navigator, let cursor = validCursor() else { return }
        guard let target = firstSpeakable(atOrBefore: navigator.previousSentence(before: cursor)) else { return }
        Self.log.info("nav previousSentence -> \(self.describe(target))")
        dispatch(.navigate(to: target), isUserJump: true)
    }

    func nextParagraph() {
        guard let navigator, let cursor = validCursor() else { return }
        guard let target = firstSpeakable(atOrAfter: navigator.nextParagraph(after: cursor)) else { return }
        Self.log.info("nav nextParagraph -> \(self.describe(target))")
        dispatch(.navigate(to: target), isUserJump: true)
    }

    func previousParagraph() {
        guard let navigator, let cursor = validCursor() else { return }
        guard let target = firstSpeakable(atOrBefore: navigator.previousParagraph(before: cursor)) else { return }
        Self.log.info("nav previousParagraph -> \(self.describe(target))")
        dispatch(.navigate(to: target), isUserJump: true)
    }

    /// First speakable sentence of the next playable chapter.
    func nextChapter() {
        guard let navigator, let cursor = validCursor() else { return }
        var chapterIndex = cursor.chapterIndex
        while let start = navigator.nextChapterStart(after: chapterIndex) {
            if let target = firstSpeakable(atOrAfter: start, limitToChapter: start.chapterIndex) {
                Self.log.info("nav nextChapter -> \(self.describe(target))")
                dispatch(.navigate(to: target), isUserJump: true)
                return
            }
            chapterIndex = start.chapterIndex
        }
    }

    /// First speakable sentence of the previous playable chapter.
    func previousChapter() {
        guard let navigator, let cursor = validCursor() else { return }
        var chapterIndex = cursor.chapterIndex
        while let start = navigator.previousChapterStart(before: chapterIndex) {
            if let target = firstSpeakable(atOrAfter: start, limitToChapter: start.chapterIndex) {
                Self.log.info("nav previousChapter -> \(self.describe(target))")
                dispatch(.navigate(to: target), isUserJump: true)
                return
            }
            chapterIndex = start.chapterIndex
        }
    }

    func jumpToChapter(_ index: Int, fragment: String? = nil) {
        guard let navigator, let book = openBook else { return }
        var raw = navigator.chapterStart(index)
        if let fragment, book.parsed.chapters.indices.contains(index) {
            let blocks = book.parsed.chapters[index].blocks
            if let blockIndex = blocks.firstIndex(where: { $0.anchorIDs.contains(fragment) }) {
                raw = navigator.clamp(TextPosition(chapterIndex: index, blockIndex: blockIndex, sentenceIndex: 0))
            }
        }
        guard let raw else { return }
        // TOC targets may be visible-but-unspeakable; land on the nearest
        // speakable sentence so Play works immediately.
        let target = firstSpeakable(atOrAfter: raw) ?? raw
        Self.log.info("nav tocChapter(\(index)) -> \(self.describe(target))")
        dispatch(.navigate(to: target), isUserJump: true)
    }

    /// Reposition from a sentence tap, search result, or bookmark.
    func jump(to position: TextPosition) {
        guard let navigator else { return }
        let target = navigator.clamp(position)
        Self.log.info("nav jump -> \(self.describe(target))")
        dispatch(.navigate(to: target), isUserJump: true)
    }

    /// Reposition and start playing ("Read From Here").
    func playFrom(_ position: TextPosition) {
        guard let navigator else { return }
        let clamped = navigator.clamp(position)
        let target = firstSpeakable(atOrAfter: clamped) ?? clamped
        Self.log.info("nav playFrom -> \(self.describe(target))")
        dispatch(.playFrom(target), isUserJump: true)
    }

    /// Scroll the reader back to the cursor without changing anything.
    func revealCurrentPosition() {
        scrollRequestID += 1
    }

    private func validCursor() -> TextPosition? {
        guard let navigator, let cursor = snapshot.cursor else { return nil }
        return navigator.clamp(cursor)
    }

    // MARK: - Settings reactions

    /// Rate slider changes stream continuously; debounce so the sentence
    /// restarts once, not dozens of times mid-drag.
    func rateDidChange() {
        rateDebounceTask?.cancel()
        rateDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            Self.log.info("rate change applied")
            self?.dispatch(.settingsRequireRestart)
        }
    }

    func voiceDidChange() {
        Self.log.info("voice change applied")
        dispatch(.settingsRequireRestart)
    }

    /// Skip settings or pronunciation rules changed: rebuild the queue with
    /// the same cursor; restart speech if the cursor's sentence is affected.
    func speechContentDidChange() {
        queueChapterIndex = -1
        guard let cursor = snapshot.cursor else { return }
        rebuildQueueIfNeeded(forChapter: cursor.chapterIndex)
        if speechText(at: cursor) == nil, let target = firstSpeakable(atOrAfter: cursor) {
            dispatch(.navigate(to: target))
        } else {
            dispatch(.settingsRequireRestart)
        }
    }

    // MARK: - Speakability resolution

    /// Speech text for an exact position, or nil when it isn't speakable.
    private func speechText(at position: TextPosition) -> String? {
        guard let items = items(forChapter: position.chapterIndex) else { return nil }
        guard let item = items.first(where: { $0.position == position }) else { return nil }
        return item.speechText.isEmpty ? nil : item.speechText
    }

    /// Nearest speakable position at or after `position` (crossing chapters),
    /// optionally confined to one chapter.
    private func firstSpeakable(atOrAfter position: TextPosition?, limitToChapter: Int? = nil) -> TextPosition? {
        guard var position, let navigator else { return nil }
        while true {
            if let limitToChapter, position.chapterIndex != limitToChapter { return nil }
            if let items = items(forChapter: position.chapterIndex),
               let item = items.first(where: { $0.position >= position && !$0.speechText.isEmpty }) {
                return item.position
            }
            guard let next = navigator.nextChapterStart(after: position.chapterIndex) else { return nil }
            position = next
        }
    }

    /// Nearest speakable position at or before `position` (crossing chapters).
    private func firstSpeakable(atOrBefore position: TextPosition?) -> TextPosition? {
        guard var current = position, let navigator else { return nil }
        while true {
            if let items = items(forChapter: current.chapterIndex) {
                if let item = items.last(where: { $0.position <= current && !$0.speechText.isEmpty }) {
                    return item.position
                }
            }
            // Nothing speakable at or before within this chapter: step to the
            // end of the previous chapter.
            guard let previousStart = navigator.previousChapterStart(before: current.chapterIndex) else { return nil }
            guard let lastSentence = lastSentence(inChapter: previousStart.chapterIndex, navigator: navigator) else { return nil }
            current = lastSentence
        }
    }

    private func lastSentence(inChapter chapterIndex: Int, navigator: BookNavigator) -> TextPosition? {
        guard let book = openBook, book.parsed.chapters.indices.contains(chapterIndex) else { return nil }
        let blocks = book.parsed.chapters[chapterIndex].blocks
        for blockIndex in blocks.indices.reversed() where !blocks[blockIndex].sentences.isEmpty {
            return TextPosition(
                chapterIndex: chapterIndex,
                blockIndex: blockIndex,
                sentenceIndex: blocks[blockIndex].sentences.count - 1
            )
        }
        return nil
    }

    // MARK: - Queue

    private func items(forChapter chapterIndex: Int) -> [SpeechItem]? {
        guard let book = openBook, let settings, let appModel,
              book.parsed.chapters.indices.contains(chapterIndex) else { return nil }
        if chapterIndex == queueChapterIndex {
            return chapterItems
        }
        // Probing a non-current chapter: build without caching.
        return queueBuilder.buildItems(
            for: book.parsed.chapters[chapterIndex],
            settings: settings.skipSettings,
            pronunciationRules: appModel.effectiveRules(for: book.record)
        )
    }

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

    /// The TOC entry whose section contains the cursor — the correct label
    /// when a spine document holds many TOC chapters (omnibus files).
    var currentTOCEntry: TOCEntry? {
        guard let position = currentPosition else { return nil }
        return tocResolver?.entry(for: position)
    }

    /// Display title for the cursor's section (TOC-entry accurate, with
    /// spine-chapter fallback).
    var currentSectionTitle: String {
        guard let position = currentPosition, let book = openBook else { return "" }
        return tocResolver?.title(for: position, in: book.parsed) ?? ""
    }

    /// Displayed progress under the user's selected scope. Purely semantic
    /// (sentence counts + section classification) — independent of window
    /// size, font size, or pagination mode. Switching scope never moves the
    /// cursor; only this number changes.
    var progress: Double {
        guard let position = currentPosition, let progressCalculator else { return 0 }
        return progressCalculator.progress(at: position, scope: settings?.progressScope ?? .entireBook)
    }

    private func savePosition(force: Bool = false) {
        guard let appModel, let book = openBook, let position = currentPosition,
              let progressCalculator else { return }
        if !force, Date.now.timeIntervalSince(lastSavedPositionDate) < 3 { return }
        lastSavedPositionDate = .now
        appModel.savePosition(
            enrich(position),
            progressEntire: progressCalculator.progress(at: position, scope: .entireBook),
            progressMain: progressCalculator.progress(at: position, scope: .mainContentOnly),
            for: book.record.id
        )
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

    // MARK: - Diagnostics

    private func describe(_ position: TextPosition?) -> String {
        guard let position else { return "nil" }
        return "\(position.chapterIndex).\(position.blockIndex).\(position.sentenceIndex)"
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
        _ = position
        let sectionTitle = currentSectionTitle
        if !sectionTitle.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = sectionTitle
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = state == .playing ? .playing : .paused
    }
}
