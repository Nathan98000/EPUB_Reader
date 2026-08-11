import EPUBCore
import SwiftUI

struct SearchResult: Identifiable {
    let id = UUID()
    var position: TextPosition
    var chapterTitle: String
    var context: String
}

/// In-book text search with jump-to-result.
struct SearchSheet: View {
    let openBook: OpenBook
    @Environment(PlayerModel.self) private var player
    @Environment(UIState.self) private var uiState
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var hasSearched = false

    var body: some View {
        VStack(spacing: 0) {
            TextField("Find in book", text: $query)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .padding(16)
                .onSubmit(runSearch)

            Divider()

            if results.isEmpty {
                ContentUnavailableView {
                    Label(
                        hasSearched ? "No Matches" : "Find in Book",
                        systemImage: "magnifyingglass"
                    )
                } description: {
                    Text(hasSearched
                         ? "No matches for “\(query)”."
                         : "Type a word or phrase and press Return.")
                }
                .frame(maxHeight: .infinity)
            } else {
                List(results) { result in
                    Button {
                        jump(to: result)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(result.chapterTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(result.context)
                                .lineLimit(3)
                        }
                        .padding(.vertical, 3)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
            }

            Divider()
            HStack {
                if !results.isEmpty {
                    Text("^[\(results.count) match](inflect: true)")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 480, height: 460)
        .onAppear { uiState.textEntryActive = true }
        .onDisappear { uiState.textEntryActive = false }
    }

    private func runSearch() {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        hasSearched = true
        results = []
        guard needle.count >= 2 else { return }
        var found: [SearchResult] = []
        for chapter in openBook.parsed.chapters {
            for (blockIndex, block) in chapter.blocks.enumerated() {
                for (sentenceIndex, sentence) in block.sentences.enumerated()
                where sentence.text.localizedStandardContains(needle) {
                    found.append(SearchResult(
                        position: TextPosition(
                            chapterIndex: chapter.index,
                            blockIndex: blockIndex,
                            sentenceIndex: sentenceIndex
                        ),
                        chapterTitle: chapter.title,
                        context: sentence.text
                    ))
                    if found.count >= 500 { break }
                }
            }
        }
        results = found
    }

    private func jump(to result: SearchResult) {
        player.jump(to: result.position)
        dismiss()
    }
}
