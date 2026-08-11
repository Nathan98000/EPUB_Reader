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
                Button("Import Book", systemImage: "plus", action: startImport)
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
        ContentUnavailableView {
            Label("No Books Yet", systemImage: "books.vertical")
        } description: {
            Text("Import an EPUB or drop one anywhere in this window. Everything stays on your Mac.")
        } actions: {
            Button("Import Book…", action: startImport)
                .buttonStyle(.borderedProminent)
        }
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
