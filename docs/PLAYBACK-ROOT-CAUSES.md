# Playback defect root-cause analysis

## Round 2 (2026-08-12): the delegate-attribution leak

After the round-1 rewrite below, navigation and mid-speech setting changes
still misbehaved in real use (next/previous appearing dead; speed/voice
changes skipping ahead a paragraph or more), even though the model-level
self-test passed. Root cause, empirically verified with a standalone spike:

**`AVSpeechSynthesizer`'s delegate belongs to the synthesizer, not the
utterance — and the cancelled utterance's `didFinish` is routinely delivered
to whichever delegate is installed at delivery time.** The round-1 "session
ID" guard identified the *delegate object*, so a stale finish arriving after
the delegate swap was attributed to the *new* session, passed every check,
and advanced the queue. The spike showed this happens on essentially **every
interrupt** (12/12 cycles). Consequences:

- Next Sentence while playing: +1 (navigation) then +1 (stale finish) = 2.
- Previous Sentence: −1 then +1 = 0 ("button does nothing").
- Each speed/voice change while speaking: +1 per change; a slider drag or
  repeated changes = "resumes a paragraph or two later".

Why round-1 verification missed it: the self-test asserted cursor positions
*synchronously* after each action — the stale callback lands ~100–500 ms
later. The self-test now waits past the delivery window ("settles at exactly
+1") and runs rapid-change sequences; a live-log capture during the test
showed 14 stale finishes dropped in 45 seconds.

### Fix (two independent layers)

1. **Utterance-identity validation** (`SpeechEngine.UtteranceSession`):
   delegate callbacks carry the utterance object; a session forwards a
   callback only if it is for the session's *own* utterance
   (`ObjectIdentifier` comparison in the nonisolated callback context).
   Foreign/stale utterances are dropped and logged
   (`org.epubreader.app/engine`).
2. **Playback generations** (`PlaybackReducer`, EPUBCore): a pure,
   unit-tested state machine owns the cursor and a generation counter. Every
   utterance belongs to a generation; navigation, voice/rate changes, Read
   From Here, TOC jumps, and stop all bump it. `utteranceFinished(generation:)`
   with a stale generation is a no-op — cancellation can never be treated as
   completion, and automatic advancement can only follow a genuine completion
   of the active generation. 19 reducer tests cover the user-visible
   scenarios, including rapid setting-change bursts.

A third, unrelated defect fixed in the same pass: menu keyboard shortcuts
(Space/arrows) were permanently disabled because `Commands` captured model
references directly — `Commands` bodies have no invalidation mechanism for
plain captures, so the initial `openBook == nil` disabled state stuck. The
commands now read a `FocusedValue` published by the reader scene, the
supported re-evaluation path.

### Playback-position bookkeeping (current architecture)

| Concern | Owner | Representation |
| --- | --- | --- |
| Current book | `AppModel.openBook` | `OpenBook` (record + `ParsedBook`) |
| Chapter / block / sentence | `PlaybackReducer.Snapshot.cursor` — the **single authoritative cursor** | `TextPosition` (semantic indices; equality/order ignore recovery metadata) |
| Current utterance | `SpeechEngine.currentSession` | one `UtteranceSession` per utterance (generation + utterance identity) |
| Word range within utterance | `SpeechEngine.onWordRange` (not currently rendered) | UTF-16 range, generation-tagged |
| Displayed highlight | derived: `BlockView` reads `player.currentPosition` | pure function of cursor + highlight mode |
| Viewport following | derived: Continuous/Paged readers observe cursor | scroll/page-turn side effect only |
| Persisted position | `BookRecord.position`, written by `PlayerModel.savePosition` | enriched `TextPosition` (href + sentence prefix for recovery) |
| UI mirrors (`state`, `currentPosition`) | `PlayerModel` `@Observable` properties | assigned from the reducer snapshot after every event; never mutated elsewhere |

Everything the user can do becomes a reducer `Event`; there are no competing
cursors. `PlayerModel` only resolves *speakable* targets (via `BookNavigator`
+ `SpeechQueueBuilder`), applies chapter policies, executes effects on the
engine, and persists.

---

# Round 1 (2026-08-11)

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
