import EPUBCore
import SwiftUI

/// Renders one block with sentence-level tap targets and playback highlighting.
struct BlockView: View {
    let block: Block
    let blockIndex: Int
    let chapterIndex: Int
    let resourceRoot: URL

    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player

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

        for (index, sentence) in block.sentences.enumerated() {
            guard let range = Range(sentence.range, in: attributed) else { continue }
            attributed[range].link = URL(string: "epubpos://\(chapterIndex)/\(blockIndex)/\(index)")
            if isCurrentBlock, highlightSentence, index == currentSentenceIndex, player.state != .stopped {
                attributed[range].backgroundColor = highlightColor
            }
        }
        return attributed
    }

    private var highlightColor: Color {
        .accentColor.opacity(0.24)
    }

    private func readFromHere() {
        player.jump(to: TextPosition(chapterIndex: chapterIndex, blockIndex: blockIndex, sentenceIndex: 0))
        if !player.isPlaying {
            player.play()
        }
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
            }
        }
        .task(id: imagePath) {
            guard let imagePath else { return }
            let decoded = imagePath.removingPercentEncoding ?? imagePath
            image = NSImage(contentsOf: resourceRoot.appending(path: decoded))
        }
    }
}
