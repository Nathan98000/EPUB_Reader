import Foundation
import Testing
@testable import EPUBCore

/// Regression tests for the playback state machine — in particular the
/// generation invariant: callbacks from cancelled/superseded utterances must
/// never advance playback, no matter when they are delivered.
@Suite struct PlaybackReducerTests {
    let reducer = PlaybackReducer()

    private func pos(_ c: Int, _ b: Int, _ s: Int) -> TextPosition {
        TextPosition(chapterIndex: c, blockIndex: b, sentenceIndex: s)
    }

    /// A machine positioned at the start, in the given state.
    private func snapshot(state: PlaybackReducer.State, cursor: TextPosition? = nil, generation: Int = 0, resumable: Bool = false) -> PlaybackReducer.Snapshot {
        var s = PlaybackReducer.Snapshot()
        s.state = state
        s.cursor = cursor
        s.generation = generation
        s.resumable = resumable
        return s
    }

    // MARK: - Transport basics

    @Test func playFromStoppedSpeaksCursor() {
        let s0 = snapshot(state: .stopped, cursor: pos(0, 0, 0))
        let (s1, effect) = reducer.reduce(s0, .play)
        #expect(s1.state == .playing)
        #expect(effect == .speak(at: pos(0, 0, 0), generation: s1.generation))
    }

    @Test func pauseAndResumeInPlace() {
        var s = snapshot(state: .stopped, cursor: pos(0, 1, 0))
        (s, _) = reducer.reduce(s, .play)
        let genWhilePlaying = s.generation

        var effect: PlaybackReducer.Effect
        (s, effect) = reducer.reduce(s, .pause)
        #expect(s.state == .paused && s.resumable)
        #expect(effect == .pauseEngine)

        (s, effect) = reducer.reduce(s, .play)
        #expect(s.state == .playing)
        #expect(effect == .resumeEngine)
        // Resuming keeps the same utterance and generation valid.
        #expect(s.generation == genWhilePlaying)

        // Its eventual natural finish still advances.
        (s, effect) = reducer.reduce(s, .utteranceFinished(generation: genWhilePlaying, next: pos(0, 1, 1)))
        #expect(s.cursor == pos(0, 1, 1))
        #expect(effect == .speak(at: pos(0, 1, 1), generation: s.generation))
    }

    @Test func resumeFailureRestartsSentence() {
        var s = snapshot(state: .paused, cursor: pos(0, 2, 1), generation: 5, resumable: true)
        var effect: PlaybackReducer.Effect
        (s, effect) = reducer.reduce(s, .play)
        #expect(effect == .resumeEngine)
        (s, effect) = reducer.reduce(s, .resumeFailed)
        #expect(effect == .speak(at: pos(0, 2, 1), generation: s.generation))
        #expect(s.state == .playing)
    }

    // MARK: - The stale-callback invariant

    @Test func staleFinishAfterVoiceChangeIsIgnored() {
        // Speaking sentence S…
        var s = snapshot(state: .stopped, cursor: pos(1, 3, 0))
        (s, _) = reducer.reduce(s, .play)
        let oldGeneration = s.generation

        // …user changes voice: sentence restarts under a new generation.
        var effect: PlaybackReducer.Effect
        (s, effect) = reducer.reduce(s, .settingsRequireRestart)
        #expect(effect == .speak(at: pos(1, 3, 0), generation: s.generation))
        #expect(s.generation != oldGeneration)

        // The cancelled utterance's finish callback arrives late,
        // carrying what the OS thinks is a completed utterance.
        let before = s
        (s, effect) = reducer.reduce(s, .utteranceFinished(generation: oldGeneration, next: pos(1, 3, 1)))
        #expect(effect == PlaybackReducer.Effect.none)
        #expect(s == before) // cursor still at S — no advancement

        // The restarted utterance's own finish advances exactly once.
        (s, effect) = reducer.reduce(s, .utteranceFinished(generation: s.generation, next: pos(1, 3, 1)))
        #expect(s.cursor == pos(1, 3, 1))
    }

    @Test func staleFinishAfterSpeedChangeIsIgnored() {
        var s = snapshot(state: .stopped, cursor: pos(2, 0, 0))
        (s, _) = reducer.reduce(s, .play)
        let oldGeneration = s.generation
        (s, _) = reducer.reduce(s, .settingsRequireRestart) // speed change
        let before = s
        let (after, effect) = reducer.reduce(s, .utteranceFinished(generation: oldGeneration, next: pos(2, 5, 0)))
        #expect(effect == PlaybackReducer.Effect.none)
        #expect(after == before)
    }

    @Test func staleFinishAfterNavigationIsIgnored() {
        var s = snapshot(state: .stopped, cursor: pos(0, 1, 0))
        (s, _) = reducer.reduce(s, .play)
        let oldGeneration = s.generation

        // User presses Next Sentence: explicit navigation, new generation.
        (s, _) = reducer.reduce(s, .navigate(to: pos(0, 1, 1)))
        #expect(s.cursor == pos(0, 1, 1))

        // The interrupted utterance's terminal callback must not advance again
        // (this was the double-skip: +1 nav then +1 stale = 2 sentences).
        let before = s
        let (after, effect) = reducer.reduce(s, .utteranceFinished(generation: oldGeneration, next: pos(0, 1, 2)))
        #expect(effect == PlaybackReducer.Effect.none)
        #expect(after.cursor == before.cursor)
    }

    @Test func finishWhileNotPlayingNeverAdvances() {
        let s = snapshot(state: .paused, cursor: pos(0, 1, 0), generation: 7)
        let (after, effect) = reducer.reduce(s, .utteranceFinished(generation: 7, next: pos(0, 1, 1)))
        #expect(effect == PlaybackReducer.Effect.none)
        #expect(after.cursor == pos(0, 1, 0))
    }

    // MARK: - Navigation state preservation

    @Test func navigationWhilePlayingKeepsPlayingFromTarget() {
        var s = snapshot(state: .stopped, cursor: pos(0, 0, 0))
        (s, _) = reducer.reduce(s, .play)
        let (after, effect) = reducer.reduce(s, .navigate(to: pos(0, 2, 0)))
        #expect(after.state == .playing)
        #expect(after.cursor == pos(0, 2, 0))
        #expect(effect == .speak(at: pos(0, 2, 0), generation: after.generation))
    }

    @Test func navigationWhilePausedStaysPausedAndSilent() {
        let s = snapshot(state: .paused, cursor: pos(0, 1, 0), generation: 3, resumable: true)
        let (after, effect) = reducer.reduce(s, .navigate(to: pos(0, 1, 1)))
        #expect(after.state == .paused)
        #expect(after.cursor == pos(0, 1, 1))
        #expect(!after.resumable) // old paused utterance is obsolete
        #expect(effect == .stopEngine)
    }

    @Test func navigationWhileStoppedJustMovesCursor() {
        let s = snapshot(state: .stopped, cursor: pos(0, 1, 0))
        let (after, effect) = reducer.reduce(s, .navigate(to: pos(3, 0, 0)))
        #expect(after.state == .stopped)
        #expect(after.cursor == pos(3, 0, 0))
        #expect(effect == .stopEngine)
    }

    @Test func settingsChangeWhilePausedDiscardsUtteranceButStaysPaused() {
        let s = snapshot(state: .paused, cursor: pos(1, 1, 1), generation: 4, resumable: true)
        let (after, effect) = reducer.reduce(s, .settingsRequireRestart)
        #expect(after.state == .paused)
        #expect(!after.resumable)
        #expect(effect == .stopEngine)
        // Play after the change restarts the same sentence.
        let (resumed, playEffect) = reducer.reduce(after, .play)
        #expect(playEffect == .speak(at: pos(1, 1, 1), generation: resumed.generation))
    }

    @Test func settingsChangeWhileStoppedDoesNothing() {
        let s = snapshot(state: .stopped, cursor: pos(0, 0, 0))
        let (after, effect) = reducer.reduce(s, .settingsRequireRestart)
        #expect(after == s)
        #expect(effect == PlaybackReducer.Effect.none)
    }

    // MARK: - End of content

    @Test func finishWithNoNextStops() {
        var s = snapshot(state: .stopped, cursor: pos(9, 5, 3))
        (s, _) = reducer.reduce(s, .play)
        let (after, effect) = reducer.reduce(s, .utteranceFinished(generation: s.generation, next: nil))
        #expect(after.state == .stopped)
        #expect(after.cursor == pos(9, 5, 3)) // cursor stays for resume
        #expect(effect == .stopEngine)
    }

    // MARK: - Rapid sequences (deterministic cursor under bursts)

    @Test func rapidDoubleSpeedChange() {
        var s = snapshot(state: .stopped, cursor: pos(1, 0, 0))
        (s, _) = reducer.reduce(s, .play)
        let gen0 = s.generation
        (s, _) = reducer.reduce(s, .settingsRequireRestart)
        let gen1 = s.generation
        (s, _) = reducer.reduce(s, .settingsRequireRestart)

        // Both superseded utterances report in; neither may advance.
        var effect: PlaybackReducer.Effect
        let before = s
        (s, effect) = reducer.reduce(s, .utteranceFinished(generation: gen0, next: pos(1, 0, 1)))
        #expect(effect == PlaybackReducer.Effect.none && s == before)
        (s, effect) = reducer.reduce(s, .utteranceFinished(generation: gen1, next: pos(1, 0, 1)))
        #expect(effect == PlaybackReducer.Effect.none && s == before)
        #expect(s.cursor == pos(1, 0, 0))
    }

    @Test func rapidVoiceThenSpeedChange() {
        var s = snapshot(state: .stopped, cursor: pos(2, 2, 0))
        (s, _) = reducer.reduce(s, .play)
        let gens = [s.generation]
        (s, _) = reducer.reduce(s, .settingsRequireRestart) // voice
        let gen1 = s.generation
        (s, _) = reducer.reduce(s, .settingsRequireRestart) // speed
        for g in gens + [gen1] {
            let (after, effect) = reducer.reduce(s, .utteranceFinished(generation: g, next: pos(2, 9, 0)))
            #expect(effect == PlaybackReducer.Effect.none)
            #expect(after.cursor == pos(2, 2, 0))
        }
    }

    @Test func speedChangeThenNextSentence() {
        var s = snapshot(state: .stopped, cursor: pos(0, 1, 0))
        (s, _) = reducer.reduce(s, .play)
        let gen0 = s.generation
        (s, _) = reducer.reduce(s, .settingsRequireRestart)
        let gen1 = s.generation
        (s, _) = reducer.reduce(s, .navigate(to: pos(0, 1, 1)))

        // Stale finishes from both prior utterances: ignored.
        for g in [gen0, gen1] {
            let (after, effect) = reducer.reduce(s, .utteranceFinished(generation: g, next: pos(0, 1, 2)))
            #expect(effect == PlaybackReducer.Effect.none)
            #expect(after.cursor == pos(0, 1, 1))
        }
        // Exactly one sentence beyond the navigation target after the real finish.
        let (after, _) = reducer.reduce(s, .utteranceFinished(generation: s.generation, next: pos(0, 1, 2)))
        #expect(after.cursor == pos(0, 1, 2))
    }

    @Test func nextSentenceThenImmediateVoiceChange() {
        var s = snapshot(state: .stopped, cursor: pos(0, 1, 0))
        (s, _) = reducer.reduce(s, .play)
        (s, _) = reducer.reduce(s, .navigate(to: pos(0, 1, 1)))
        let navGen = s.generation
        (s, _) = reducer.reduce(s, .settingsRequireRestart)

        let (after, effect) = reducer.reduce(s, .utteranceFinished(generation: navGen, next: pos(0, 1, 2)))
        #expect(effect == PlaybackReducer.Effect.none)
        #expect(after.cursor == pos(0, 1, 1)) // still the navigation target
    }

    @Test func playFromAlwaysRestartsAtTarget() {
        var s = snapshot(state: .paused, cursor: pos(0, 4, 0), generation: 2, resumable: true)
        let (after, effect) = reducer.reduce(s, .playFrom(pos(3, 1, 0)))
        #expect(after.state == .playing)
        #expect(after.cursor == pos(3, 1, 0))
        #expect(effect == .speak(at: pos(3, 1, 0), generation: after.generation))
        s = after
        // Old paused utterance finishing late: ignored.
        let (final, staleEffect) = reducer.reduce(s, .utteranceFinished(generation: 2, next: pos(0, 4, 1)))
        #expect(staleEffect == PlaybackReducer.Effect.none)
        #expect(final.cursor == pos(3, 1, 0))
    }

    /// Every generation is single-use: even a *current-generation* finish
    /// advances at most once, because advancing bumps the generation.
    @Test func duplicateFinishOfSameGenerationAdvancesOnlyOnce() {
        var s = snapshot(state: .stopped, cursor: pos(0, 0, 0))
        (s, _) = reducer.reduce(s, .play)
        let gen = s.generation
        (s, _) = reducer.reduce(s, .utteranceFinished(generation: gen, next: pos(0, 0, 1)))
        #expect(s.cursor == pos(0, 0, 1))
        let (after, effect) = reducer.reduce(s, .utteranceFinished(generation: gen, next: pos(0, 0, 2)))
        #expect(effect == PlaybackReducer.Effect.none)
        #expect(after.cursor == pos(0, 0, 1))
    }
}
