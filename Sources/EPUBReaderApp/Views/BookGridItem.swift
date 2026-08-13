import EPUBCore
import SwiftUI

struct BookGridItem: View {
    let book: BookRecord
    let onOpen: () -> Void
    let onRemove: () -> Void
    let onInfo: () -> Void

    @Environment(AppModel.self) private var appModel
    @Environment(AppSettings.self) private var settings

    private var isOpening: Bool {
        appModel.openingBookID == book.id
    }

    /// Progress under the user's selected scope, consistent with the reader.
    private var displayedProgress: Double {
        switch settings.progressScope {
        case .entireBook: book.progress
        case .mainContentOnly: book.progressMainOnly ?? book.progress
        }
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 10) {
                BookCoverView(book: book)
                    .overlay {
                        if isOpening {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(.black.opacity(0.35))
                                ProgressView()
                                    .controlSize(.regular)
                                    .accessibilityLabel("Opening \(book.title)")
                            }
                            .transition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: 0.15), value: isOpening)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(.callout)
                        .bold()
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(book.author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if displayedProgress > 0 {
                        ProgressView(value: displayedProgress)
                            .controlSize(.small)
                            .tint(.accentColor)
                        Text(displayedProgress, format: .percent.precision(.fractionLength(0)))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(appModel.openingBookID != nil)
        .contextMenu {
            Button("Open", action: onOpen)
            Button("Book Info…", action: onInfo)
            Button("Reveal Original in Finder", action: revealOriginal)
                .disabled(book.originalPath == nil)
            Divider()
            Button("Remove from Library…", role: .destructive, action: onRemove)
        }
        .accessibilityLabel("\(book.title) by \(book.author), \(Int(book.progress * 100)) percent read")
    }

    private func revealOriginal() {
        guard let path = book.originalPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }
}

/// Cover image with a graceful generated fallback.
struct BookCoverView: View {
    let book: BookRecord
    @State private var cover: NSImage?

    var body: some View {
        ZStack {
            if let cover {
                Image(nsImage: cover)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                fallbackCover
            }
        }
        .frame(minHeight: 210, maxHeight: 240)
        .frame(maxWidth: .infinity)
        .clipShape(.rect(cornerRadius: 8))
        .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
        .task(id: book.coverFileName) {
            if let url = book.coverURL {
                cover = NSImage(contentsOf: url)
            }
        }
    }

    private var fallbackCover: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hue: hue, saturation: 0.35, brightness: 0.45),
                         Color(hue: hue, saturation: 0.5, brightness: 0.25)],
                startPoint: .top, endPoint: .bottom
            )
            VStack(spacing: 8) {
                Text(book.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                Text(book.author)
                    .font(.caption)
                    .opacity(0.8)
            }
            .foregroundStyle(.white)
            .padding(14)
        }
    }

    /// Stable per-book hue so fallback covers are distinguishable.
    private var hue: Double {
        Double(abs(book.title.hashValue % 360)) / 360.0
    }
}

struct BookInfoSheet: View {
    let book: BookRecord
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                BookCoverView(book: book)
                    .frame(width: 110)
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).font(.title2).bold()
                    Text(book.author).foregroundStyle(.secondary)
                    Spacer().frame(height: 8)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        infoRow("Publisher", book.metadata.publisher)
                        infoRow("Published", book.metadata.publicationDate)
                        infoRow("Language", book.metadata.language)
                        infoRow("Identifier", book.metadata.identifier)
                        infoRow("Added", book.addedDate.formatted(date: .abbreviated, time: .omitted))
                    }
                    .font(.callout)
                }
            }
            if let description = book.metadata.bookDescription {
                ScrollView {
                    Text(description)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    @ViewBuilder
    private func infoRow(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(label).foregroundStyle(.secondary)
                Text(value)
            }
        }
    }
}
