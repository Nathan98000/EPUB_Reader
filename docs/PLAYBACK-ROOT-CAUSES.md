# Playback defect root-cause analysis (2026-08-11)

Five reported defects — voice change malfunctions, speed change malfunctions,
highlight desync, dead sentence navigation, dead chapter navigation — trace to
**one shared root cause plus two aggravators** in the original playback code.

## Root cause 1 (primary): `stopSpeaking` fires `didFinish`, and the finish
## token was read at delivery time, not capture time

Empirically verified with a standalone spike (`AVSpeechSynthesizer`, macOS 26):

- `stopSpeaking(at: .immediate)` fires **`didFinish`** for the interrupted
  utterance — **`didCancel` never fires at all** on this OS. The original
  engine assumed the opposite (cancellation → `didCancel` → ignored).
- The delegate callback hopped to the main actor with
  `Task { onUtteranceFinished(self.currentToken) }` — reading the *mutable*
  token **when the task ran**, not when the callback fired. By then, the
  interrupting `speak()` had already installed the new token.

Sequence for every interrupt (voice change, speed change, navigation while
playing, Read From Here, TOC jump):

1. UI calls into the player → `engine.stop()` + `engine.speak(next)` run
   synchronously.
2. The OS then delivers `didFinish` for the *old* utterance.
3. The hop task reads the *new* token → passes the staleness check →
   `utteranceFinished` advances the queue and restarts speech.
4. That restart is itself an interrupt → another spurious `didFinish` → a
   cascade of skipped sentences.

Observable symptoms match exactly: "previous sentence" moved back one then
spuriously advanced one (net zero — "button does not work"); speed/voice
changes cascaded forward through sentences ("malfunction"); the highlight
followed the runaway cursor ("not synchronized").

## Root cause 2: playback state distributed across layers

`chapterItemIndex`, `currentPosition`, and the queue were mutated in four
places (`step`, `afterStep`, `jump`, `speakCurrentItem`, chapter transition),
and voice/rate reactions lived in the view layer (`onChange` in `ReaderView`)
rather than the player. Any exception path (empty chapter, stale index) let
the pieces drift apart, and there was no single invariant-preserving entry
point to reason about.

## Root cause 3: navigation semantics entangled with the speech queue

Sentence/paragraph/chapter movement was computed against the *speech queue*
(which reflects skip settings) rather than the *book structure*, so boundary
cases (skipped blocks, empty chapters, end of book) had ad-hoc handling with
fallbacks like `?? 0` that silently teleported the cursor to a chapter start.

## Fix architecture

1. **`SpeechEngine` sessions** — each utterance gets its own delegate object
   (`UtteranceSession`) holding an **immutable** session ID; callbacks carry
   the ID captured at creation. Interruption invalidates the session (and
   detaches it) *before* `stopSpeaking`, so a stale `didFinish`/`didCancel`
   can never impersonate the current utterance regardless of OS callback
   behavior or delivery timing.
2. **One authoritative cursor** — `PlayerModel` funnels every mutation
   (transport, navigation, taps, TOC, search, bookmarks, settings changes,
   chapter transitions) through a single `apply(cursor:…)` method that
   atomically updates cursor + queue index + engine + persistence.
   Highlighting and scrolling are pure functions of the cursor.
3. **`BookNavigator` (EPUBCore)** — navigation semantics (next/previous
   sentence/paragraph/chapter, boundary clamping, skipped-block traversal)
   computed against the book structure, unit-tested independently of the UI
   and of AVSpeechSynthesizer.
