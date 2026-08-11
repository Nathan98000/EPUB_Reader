import EPUBCore
import SwiftUI

/// Toolbar menu: add a bookmark, jump to existing ones.
struct BookmarksMenu: View {
    @Environment(AppModel.self) private var appModel
    @Environment(PlayerModel.self) private var player

    private var bookmarks: [Bookmark] {
        guard let book = appModel.openBook else { return [] }
        return appModel.bookmarks(for: book.record.id)
    }

    var body: some View {
        Menu("Bookmarks", systemImage: "bookmark") {
            Button("Add Bookmark Here", systemImage: "bookmark.fill") {
                player.addBookmark()
            }
            if !bookmarks.isEmpty {
                Divider()
                ForEach(bookmarks) { bookmark in
                    Menu {
                        Button("Go to Bookmark") { jump(to: bookmark) }
                        Button("Remove", role: .destructive) {
                            appModel.removeBookmark(bookmark)
                        }
                    } label: {
                        Text(label(for: bookmark))
                    }
                }
            }
        }
        .help("Bookmarks")
    }

    private func label(for bookmark: Bookmark) -> String {
        let excerpt = bookmark.excerpt.isEmpty ? "Bookmark" : "“\(bookmark.excerpt.prefix(48))…”"
        return "\(bookmark.chapterTitle) — \(excerpt)"
    }

    private func jump(to bookmark: Bookmark) {
        player.jump(to: bookmark.position)
    }
}
