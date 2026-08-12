# Architecture

## Why Swift + SwiftUI

The requirements prioritize a native macOS experience and simple, reliable
local text-to-speech over portability. Candidates were evaluated against
those criteria:

| Criterion | Swift/SwiftUI | Flutter | Tauri | Electron |
| --- | --- | --- | --- | --- |
| Local TTS with word-level progress callbacks | `AVSpeechSynthesizer` built in | platform channel plumbing | JS bridge to `say`/WebSpeech | WebSpeech (no reliable progress) |
| Native look, menus, media keys, VoiceOver | first-class | emulated | webview | webview |
| Memory / startup | best | good | good | worst |
| EPUB parsing | Foundation `XMLDocument` (libxml2) built in | packages | JS packages | JS packages |
| Packaging | `swift build` + tiny bundle script | heavy | moderate | heavy |

`AVSpeechSynthesizer` was the deciding factor: it is on-device, ships with
every Mac, exposes `willSpeakRangeOfSpeechString` (word-level progress for
highlighting), delegate completion callbacks, per-utterance rate and voice,
and requires zero configuration or downloads. Everything else follows from
choosing the native stack: `NLTokenizer` for linguistic sentence
segmentation, `XMLDocument` for XML/XHTML parsing with HTML tidying,
`MPRemoteCommandCenter` for media keys, SwiftUI for the UI.

A technical spike (parse a real EPUB, enumerate voices, synthesize to a
buffer, receive word-range callbacks, change rate) was validated before the
app was built.

## Module layout

```
Sources/
├── EPUBCore/            UI-independent library (all logic that can be tested headlessly)
│   ├── Model/           ParsedBook, Chapter, Block, Sentence, TextPosition, TOCEntry
│   ├── EPUB/            EPUBArchive (unzip), EPUBParser (container/OPF/spine),
│   │                    NavParser (nav.xhtml + NCX), ChapterContentParser (XHTML → blocks)
│   ├── Speech/          SentenceSegmenter, CitationDetector, PronunciationRule,
│   │                    SpeechPreprocessor (skip rules + substitutions + normalization)
│   └── Persistence/     AppPaths, JSONStore (atomic), BookRecord/Bookmark, BookImporter
├── EPUBReaderApp/       SwiftUI app (MainActor-default isolation)
│   ├── Player/          SpeechEngine (AVSpeechSynthesizer wrapper), PlayerModel (state machine)
│   └── Views/           Library, Reader, PlaybackBar, Search, Bookmarks, Settings…
└── EPUBSmoke/           CLI: parse any EPUB with the real pipeline and print structure
```

## Data flow

### Parsing (import / open)

```
.epub file
  → EPUBArchive        unzip to Application Support/EPUBReader/Extracted/<bookID>
  → EPUBParser         META-INF/container.xml → OPF (metadata, manifest, spine)
  → NavParser          EPUB 3 nav.xhtml, falling back to EPUB 2 toc.ncx
  → ChapterContentParser   per spine document: XHTML → [Block]
       - block classification: heading/paragraph/blockquote/listItem/table/
         caption/footnote/image
       - whitespace collapsing, soft-hyphen removal (display-safe cleanup only)
       - footnote-marker ranges (<sup>/noteref) recorded as NSRanges
       - element ids recorded for TOC-fragment targeting
  → ReferenceSectionDetector   heading-driven marking of References/Bibliography
  → SentenceSegmenter  NLTokenizer + merge pass (initials, abbreviations)
  → ParsedBook (immutable value type)
```

### Text representations

The system distinguishes three representations of the same content, with
explicit mappings between them:

1. **Display text** (`Block.text` + `Sentence.range`) — what the user sees;
   never mutated. Footnote/annotation markers (`<sup>`, noteref anchors,
   symbol markers) remain visible, styled as superscripts.
2. **Linguistic segmentation text** — display text with annotation-marker
   ranges excised, used only to find sentence boundaries
   (`SentenceSegmenter.segment(_:excludingUTF16Ranges:)`). Boundaries are
   mapped back to display coordinates: a sentence starting at a marker starts
   after it, one ending at a marker ends before it, and markers inside a
   sentence stay inside its display range. This is why "First sentence.¹
   Second sentence." highlights as two sentences while "the result² was…"
   stays one.
3. **Speech text** (`SpeechItem.speechText`) — the skip-filtered,
   pronunciation-substituted, normalized string sent to the synthesizer.

### Speech (playback)

```
Block/Sentence (display text — never mutated)
  → shouldSkipBlock?   footnotes, tables, captions, reference sections, images
  → marker removal     footnote reference numbers stripped from speech
  → CitationDetector   conservative regex removal of (Author, 2021) / [12] forms
  → PronunciationApplier   whole-word, longest-match-first substitutions
  → normalization      collapse whitespace, drop emptied brackets
  → SpeechEngine       one AVSpeechUtterance per sentence
```

The visible text is always rendered from `Block.text` (derived directly from
the EPUB); the speech pipeline produces a parallel string that only the TTS
engine sees. This separation is deliberate and load-bearing.

## Playback engine

`PlayerModel` is an explicit state machine (`stopped / playing / paused`)
built around **one authoritative semantic cursor**: every mutation —
transport, sentence/paragraph/chapter navigation, sentence taps, TOC/search/
bookmark jumps, voice/rate/skip-setting changes, and automatic chapter
transitions — funnels through a single `apply(cursor:transport:)` method that
atomically updates the cursor, the speech-queue index, the synthesizer, and
persistence. Highlighting and scroll/page following are pure functions of the
cursor. Navigation semantics live in `BookNavigator` (EPUBCore), computed
against the book structure (not the skip-filtered queue) and unit-tested for
boundary cases: block/chapter crossings, skipped blocks, empty chapters, and
book edges.

`SpeechEngine` gives each utterance its own delegate session with an
**immutable session ID**; completion callbacks carry the ID captured when the
OS fired them, and the engine drops anything stale. This matters because on
modern macOS `stopSpeaking(.immediate)` delivers `didFinish` — not
`didCancel` — for the interrupted utterance; naïve token checks read at
delivery time create runaway skip cascades. Full analysis:
[PLAYBACK-ROOT-CAUSES.md](PLAYBACK-ROOT-CAUSES.md).

Settings changes are applied by rebuilding the current queue
(skip rules, pronunciations) or restarting the current sentence (voice, rate)
— both safe in every playback state.

## Positions

`TextPosition` is semantic — `(chapterIndex, blockIndex, sentenceIndex)` plus
a chapter href and a sentence-text prefix. Restoration validates indices and
falls back to href + prefix matching, so positions survive parser
improvements; nothing depends on pixels or scroll offsets. Positions are
saved on every pause/stop/jump and throttled (3 s) during playback.

## Rendering and highlighting

The reader has two presentation modes sharing the same block rendering and
the same semantic cursor. **Auto-Advance** (persisted; migrated from the old
"Follow Narration" key) controls viewport movement only — playback,
highlighting, and persistence always continue underneath.

- **Continuous** shows one chapter at a time in a `LazyVStack`. Each block
  reports its frame in the scroll view's bounds space via a `PreferenceKey`;
  the pure `ScrollFollowPolicy` decides whether the active block has left the
  comfortable reading zone (leave the viewport alone while it's comfortably
  visible; scroll to the upper third when it approaches the bottom). Manual
  scrolling (NSEvent scroll-wheel monitor) suspends following for ~3 s;
  explicit playback/navigation actions (play, TOC, search, bookmarks, Return
  to Playback) resume it immediately.
- **Paged** performs sentence-granular pagination: an invisible measuring
  pass renders every block at the actual content width (image blocks always
  render a measurable placeholder); blocks taller than a page are split at
  sentence boundaries using TextKit run measurement with a safety margin.
  `ChapterPaginator.pageIndex(of:)` gives **every sentence a deterministic
  page** — the mapping the reader uses for display. The displayed page is
  derived from the cursor through `PageFollowPolicy` when Auto-Advance is on
  (manual page turns hold the view for ~8 s); with Auto-Advance off, pages
  move only by hand within a chapter (a chapter transition necessarily
  re-renders the new chapter at its first page). Opening a book always
  reveals the saved position's page once. Page state updates immediately;
  only the visual push transition animates, so narration is never delayed.

Both modes resolve the same `TextPosition`, so switching modes preserves the
active sentence exactly.

Each block renders as one `Text` with an `AttributedString`:

- every sentence range carries a custom `epubpos://chapter/block/sentence`
  link; a custom `OpenURLAction` turns clicks into playback repositioning
  (tinted `.primary`, so links look like ordinary text)
- the active sentence/paragraph gets a background color
- footnote markers render as superscripts

Scroll following uses block-level `onAppear/onDisappear` visibility tracking:
the reader scrolls only when the active block is off-screen.

## Persistence

Small JSON files under `~/Library/Application Support/EPUBReader/`
(`library.json`, `bookmarks.json`, `pronunciations.json`), written atomically
(`.atomic`), read forgivingly (corrupt/missing → empty). Imported EPUBs are
copied into `Books/` (the user's original file is never touched), extracted
once into `Extracted/<bookID>/`, and covers are cached in `Covers/`.
Preferences live in `UserDefaults`.

## Concurrency

- `EPUBCore` is nonisolated, built from `Sendable` value types; parsing runs
  on a background task at book-open.
- The app target uses Swift 6.2 MainActor-default isolation; UI and playback
  state are main-actor. `AVSpeechSynthesizer` delegate callbacks are
  `nonisolated` and hop to the main actor explicitly.

## Known trade-offs

- The speed slider maps 0.5×–4× onto `AVSpeechUtterance`'s non-linear 0–1
  rate scale piecewise; labels are nominal multipliers, not measured ratios.
- Tables are read row-by-row (cells comma-joined); tables containing nested
  tables produce no speech instead of nonsense.
- "Add pronunciation from selection" is approximated with a
  paste-from-clipboard shortcut — SwiftUI does not expose `Text` selection
  contents on macOS.
- `--open-first-book` launch flag exists purely as a developer/testing hook.
