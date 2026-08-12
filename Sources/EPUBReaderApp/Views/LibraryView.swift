import EPUBCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(AppModel.self) private var appModel
    @State private var searchText = ""
    @State private var showingImporter = false
    @State private var bookPendingRemoval: BookRecord?
    @State private var bookShowingInfo: BookRecord?

    private var filteredBooks: [BookRecord] {
        let books = appModel.books.sorted {
            ($0.lastOpenedDate ?? $0.addedDate) > ($1.lastOpenedDate ?? $1.addedDate)
        }
        guard !searchText.isEmpty else { return books }
        return books.filter {
            $0.title.localizedStandardContains(searchText)
                || $0.author.localizedStandardContains(searchText)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if appModel.books.isEmpty {
                    emptyLibrary
                } else {
                    bookGrid
                }
            }
        }
        .navigationTitle("Library")
        .searchable(text: $searchText, prompt: "Title or author")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: startImport) {
                    Label("Import EPUB", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .help("Import an EPUB file into your library")
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.epub],
            allowsMultipleSelection: true,
            onCompletion: handleImport
        )
        .dropDestination(for: URL.self) { urls, _ in
            let epubs = urls.filter { $0.pathExtension.lowercased() == "epub" }
            guard !epubs.isEmpty else { return false }
            appModel.importBooks(from: epubs)
            return true
        }
        .confirmationDialog(
            "Remove “\(bookPendingRemoval?.title ?? "")” from your library?",
            isPresented: Binding(
                get: { bookPendingRemoval != nil },
                set: { if !$0 { bookPendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove from Library", role: .destructive, action: confirmRemoval)
            Button("Cancel", role: .cancel) { bookPendingRemoval = nil }
        } message: {
            Text("This removes the book and the app's private copy. The original EPUB file you imported is not deleted.")
        }
        .sheet(item: $bookShowingInfo, content: BookInfoSheet.init)
    }

    private var emptyLibrary: some View {
        VStack(spacing: 14) {
            Image(systemName: "books.vertical")
                .font(.system(size: 52))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text("Your Library")
                .font(.largeTitle)
                .bold()
            Text("Add an EPUB to start listening. Everything stays on your Mac.")
                .foregroundStyle(.secondary)
            Button(action: startImport) {
                Label("Import EPUB", systemImage: "plus")
                    .font(.title3)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut("o")
            Label("Drag and drop EPUB files here", systemImage: "arrow.down.doc")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .padding(.top, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bookGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 210), spacing: 28)], spacing: 32) {
                ForEach(filteredBooks) { book in
                    BookGridItem(
                        book: book,
                        onOpen: { open(book) },
                        onRemove: { bookPendingRemoval = book },
                        onInfo: { bookShowingInfo = book }
                    )
                }
            }
            .padding(32)
        }
        .safeAreaInset(edge: .bottom, alignment: .trailing) {
            // A always-visible, labeled import affordance in the library body,
            // in addition to the toolbar button.
            Button(action: startImport) {
                Label("Import EPUB", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .background(.regularMaterial, in: .capsule)
            .padding(16)
            .help("Import an EPUB file into your library")
        }
    }

    private func startImport() {
        showingImporter = true
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        if case .success(let urls) = result {
            appModel.importBooks(from: urls)
        }
    }

    private func open(_ book: BookRecord) {
        Task { await appModel.open(book) }
    }

    private func confirmRemoval() {
        if let book = bookPendingRemoval {
            appModel.removeBook(book)
        }
        bookPendingRemoval = nil
    }
}
