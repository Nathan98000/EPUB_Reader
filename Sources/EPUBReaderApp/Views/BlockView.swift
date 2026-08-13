import EPUBCore
import SwiftUI

/// Renders one block with sentence-level tap targets and playback highlighting.
struct BlockView: View {
    let block: Block
    let blockIndex: Int
    let chapterIndex: Int
    let resourceRoot: URL
    /// When set, renders only these consecutive sentences of the block —
    /// used by the paged reader to split blocks taller than a page.
    var sentenceSubrange: Range<Int>? = nil

    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player
    @Environment(UIState.self) private var uiState

    var body: some View {
        switch block.kind {
        case .image:
            BlockImageView(imagePath: block.imagePath, altText: block.altText, resourceRoot: resourceRoot)
        default:
            textView
                .contextMenu {
                    Button("Read From Here", systemImage: "play.fill", action: readFromHere)
                    Button("Bookmark This Paragraph", systemImage: "bookmark", action: bookmarkHere)
                    Divider()
                    Button("Copy Paragraph", systemImage: "doc.on.doc", action: copyText)
                }
        }
    }

    private var textView: some View {
        Text(attributedText)
            .font(font)
            .lineSpacing(settings.fontSize * 0.42)
            // Never compress: if a page's content overruns its fixed frame,
            // the page must clip at the bottom, not squeeze every block and
            // truncate text with ellipses.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, leadingInset)
            .overlay(alignment: .leading) {
                if case .blockquote = block.kind {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(.quaternary)
                        .frame(width: 3)
                }
            }
            .textSelection(.enabled)
            .tint(.primary) // sentence links render as ordinary text
            // VoiceOver: one element per block (per-sentence links would make
            // traversal a stop-per-sentence slog), with the pointer-only
            // interactions exposed as custom actions.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(block.text)
            .accessibilityAction(named: "Read From Here", readFromHere)
            .accessibilityAction(named: "Bookmark This Paragraph", bookmarkHere)
    }

    private var font: Font {
        switch block.kind {
        case .heading(let level):
            let scale: Double = [1.5, 1.32, 1.18, 1.1, 1.05, 1.0][min(max(level - 1, 0), 5)]
            return .system(size: settings.fontSize * scale, weight: .semibold, design: .serif)
        case .footnote, .imageCaption:
            return .system(size: settings.fontSize * 0.82, design: .serif)
        case .table:
            return .system(size: settings.fontSize * 0.88, design: .monospaced)
        case .blockquote:
            return .system(size: settings.fontSize, design: .serif).italic()
        default:
            return .system(size: settings.fontSize, design: .serif)
        }
    }

    private var leadingInset: Double {
        switch block.kind {
        case .blockquote: 16
        case .listItem: 12
        default: 0
        }
    }

    private var isCurrentBlock: Bool {
        guard let position = player.currentPosition else { return false }
        return position.chapterIndex == chapterIndex && position.blockIndex == blockIndex
    }

    private var attributedText: AttributedString {
        var attributed = AttributedString(block.text)

        if case .footnote = block.kind {
            attributed.foregroundColor = .secondary
        } else if case .imageCaption = block.kind {
            attributed.foregroundColor = .secondary
        }

        // Superscript styling for footnote markers, preserving source fidelity.
        for marker in block.noteMarkerRanges {
            if let range = Range(marker, in: attributed) {
                attributed[range].baselineOffset = settings.fontSize * 0.33
                attributed[range].font = .system(size: settings.fontSize * 0.7, design: .serif)
                attributed[range].foregroundColor = .secondary
            }
        }

        let highlightSentence = settings.highlightMode == .sentence
        let highlightParagraph = settings.highlightMode == .paragraph
        let currentSentenceIndex = player.currentPosition?.sentenceIndex

        if isCurrentBlock, highlightParagraph, player.state != .stopped {
            attributed.backgroundColor = highlightColor
        }

        // Pending click-to-read selection: a subtle neutral treatment, clearly
        // distinct from the accent-colored narration highlight. Skipped when
        // it coincides with the narrated sentence (narration wins visually).
        let pendingIndex: Int? = {
            guard let pending = uiState.pendingSelection,
                  pending.chapterIndex == chapterIndex,
                  pending.blockIndex == blockIndex
            else { return nil }
            return pending.sentenceIndex
        }()

        for (index, sentence) in block.sentences.enumerated() {
            guard let range = Range(sentence.range, in: attributed) else { continue }
            attributed[range].link = URL(string: "epubpos://\(chapterIndex)/\(blockIndex)/\(index)")
            let isNarrated = isCurrentBlock && index == currentSentenceIndex && player.state != .stopped
            if isNarrated, highlightSentence {
                attributed[range].backgroundColor = highlightColor
            } else if index == pendingIndex {
                attributed[range].backgroundColor = pendingSelectionColor
                attributed[range].underlineStyle = .single
                attributed[range].underlineColor = NSColor.secondaryLabelColor
            }
        }

        // Partial rendering for page slices: slice the fully-attributed text
        // so links, highlights, and marker styling stay aligned.
        if let subrange = sentenceSubrange,
           !block.sentences.isEmpty,
           subrange.lowerBound >= 0, subrange.upperBound <= block.sentences.count,
           !subrange.isEmpty {
            let startUTF16 = block.sentences[subrange.lowerBound].range.location
            let endSentence = block.sentences[subrange.upperBound - 1]
            let endUTF16 = endSentence.range.location + endSentence.range.length
            if let sliceRange = Range(NSRange(location: startUTF16, length: endUTF16 - startUTF16), in: attributed) {
                return AttributedString(attributed[sliceRange])
            }
        }
        return attributed
    }

    private var highlightColor: Color {
        .accentColor.opacity(0.24)
    }

    /// Faint neutral wash for the pending (click-once) selection.
    private var pendingSelectionColor: Color {
        .secondary.opacity(0.14)
    }

    private func readFromHere() {
        player.playFrom(TextPosition(
            chapterIndex: chapterIndex,
            blockIndex: blockIndex,
            sentenceIndex: sentenceSubrange?.lowerBound ?? 0
        ))
    }

    private func bookmarkHere() {
        player.addBookmark(at: TextPosition(chapterIndex: chapterIndex, blockIndex: blockIndex, sentenceIndex: 0))
    }

    private func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(block.text, forType: .string)
    }
}

struct BlockImageView: View {
    let imagePath: String?
    let altText: String?
    let resourceRoot: URL

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 420)
                    .clipShape(.rect(cornerRadius: 4))
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(altText ?? "Book illustration")
            } else {
                // Never render as an empty view: zero-size views skip layout
                // entirely, which starves the paged reader's measuring pass
                // (its geometry preference would never report a height).
                Color.clear
                    .frame(height: 1)
                    .frame(maxWidth: .infinity)
            }
        }
        .task(id: imagePath) {
            guard let imagePath else { return }
            let decoded = imagePath.removingPercentEncoding ?? imagePath
            image = NSImage(contentsOf: resourceRoot.appending(path: decoded))
        }
    }
}
