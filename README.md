# EPUB Reader

A polished, fully local EPUB text-to-speech reader for macOS. Import a book,
press Play, and listen to it like an audiobook while the text highlights and
scrolls in sync — with no cloud services, no accounts, and no internet
required.

![Platform](https://img.shields.io/badge/platform-macOS%2015%2B-blue)
![License](https://img.shields.io/badge/license-MIT-green)

## Features

- **Library** — import EPUBs via button or drag-and-drop; covers, metadata,
  and reading progress at a glance
- **Reader** — clean, serif, distraction-free chapter view with adjustable
  text size, reader width, and light/dark/system appearance
- **Two reading modes** — a continuous scrolling view and a genuinely
  paginated Paged mode with page-turn transitions; both share the same
  semantic reading position, so switching preserves your place
- **Auto-Advance** — optionally keep the spoken passage in view automatically
  (scrolling in Continuous mode, page-turning in Paged mode); turn it off to
  browse freely while listening
- **Local text-to-speech** — Apple's on-device voices via
  `AVSpeechSynthesizer`; pick any installed voice, 0.5×–4× speed
- **Synchronized highlighting** — sentence or paragraph highlighting follows
  narration; click a sentence to select it, then click it again to read from there
- **Navigation** — sentence / paragraph / chapter skipping, a collapsible
  table of contents, in-book search, and bookmarks
- **Position memory** — every book resumes exactly where you left off, even
  after quitting or restarting
- **Progress your way** — measure percent-complete against the entire book or
  main content only (notes, references, indexes, and appendices excluded via
  EPUB semantics and conservative title matching)
- **Pronunciation dictionary** — teach the voice how to say names and terms
  ("Csikszentmihalyi" → "cheeks-sent-me-high"), globally or per book; visible
  text never changes
- **Content skipping** — independently skip footnotes, endnotes, academic
  citations, tables, image captions, and reference sections from narration
  (they stay visible in the reader)
- **Sleep timer**, macOS media-key / Now Playing integration, and full
  keyboard control

## Privacy

Everything happens on your Mac. Books, reading history, bookmarks, and
pronunciation rules are stored locally under
`~/Library/Application Support/EPUBReader/`. Speech is synthesized on-device.
There is no telemetry, no analytics, and no network access required — the app
works with Wi-Fi off.

## Building

Requirements: macOS 15+, Xcode 26 (Swift 6.2+ toolchain).

```bash
# Run directly
swift run EPUBReader

# Or build a double-clickable app at dist/EPUB Reader.app
./Scripts/build-app.sh
```

To try it immediately, generate the bundled sample book:

```bash
./Scripts/make-sample-epub.sh
# then import SampleBooks/sample-book.epub via the app's Import button
```

## Testing

```bash
swift test
```

The suite covers EPUB parsing, metadata extraction, chapter ordering,
sentence segmentation, citation detection, reference-section detection,
footnote markers, pronunciation replacement, skip rules, malformed-EPUB
handling, and persistence round-trips.

There is also a CLI for inspecting how the app parses any EPUB (useful for
corpus testing and debugging imperfect books):

```bash
swift run EPUBSmoke path/to/book.epub
```

(`EPUBSmoke book.epub --import` adds the book to the app's library — quit the
app first, since the app also writes `library.json`.)

An end-to-end playback self-test drives the real speech engine (silently)
through play, mid-speech speed/voice changes, all navigation controls, pause
semantics, and persistence, then writes assertions to
`/tmp/epubreader-selftest.log`:

```bash
"dist/EPUB Reader.app/Contents/MacOS/EPUB Reader" --open-first-book --self-test --silent-tts
```

## Keyboard shortcuts

| Action              | Shortcut |
| ------------------- | -------- |
| Play / Pause        | Space    |
| Previous sentence   | ←        |
| Next sentence       | →        |
| Previous paragraph  | ⌥←       |
| Next paragraph      | ⌥→       |
| Previous chapter    | ⌘←       |
| Next chapter        | ⌘→       |
| Increase speed      | ⌘⇧.      |
| Decrease speed      | ⌘⇧,      |
| Find in book        | ⌘F       |

Shortcuts are also listed in the **Playback** menu.

## Architecture

Native Swift + SwiftUI, structured as a Swift Package:

- **EPUBCore** (library, UI-independent): EPUB unzipping and parsing
  (container → OPF → spine → XHTML content), block classification, sentence
  segmentation, citation detection, the speech preprocessing pipeline, and
  atomic JSON persistence. Fully unit-tested.
- **EPUBReaderApp** (executable): SwiftUI app — library, reader, playback
  engine (`AVSpeechSynthesizer`), settings.
- **EPUBSmoke** (executable): CLI parsing harness.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full rationale,
data-flow diagrams, and design decisions.

## Dependencies

| Library | License | Purpose |
| ------- | ------- | ------- |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | MIT | Unzipping `.epub` archives |

Everything else is Apple system frameworks (Foundation, SwiftUI, AVFoundation,
NaturalLanguage, MediaPlayer).

## Contributing

Issues and pull requests are welcome. Please:

1. Keep `EPUBCore` free of UI dependencies.
2. Add tests alongside parsing/speech changes (`swift test` must pass).
3. Never add cloud services, telemetry, or accounts — local-only operation is
   a core requirement, not a default.
4. Verify changes against real EPUBs (`swift run EPUBSmoke book.epub`).

## Non-goals

PDF support, DRM circumvention, cloud sync, AI voices/summaries, and mobile
apps are out of scope. See the requirements document for the full list.

## License

[MIT](LICENSE)
