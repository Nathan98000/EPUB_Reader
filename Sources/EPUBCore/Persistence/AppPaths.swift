import Foundation

/// Well-known on-disk locations. Everything lives under Application Support;
/// nothing ever leaves the machine.
public enum AppPaths {
    public static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL.homeDirectory.appending(path: "Library/Application Support")
        return base.appending(path: "EPUBReader")
    }

    /// Managed copies of imported EPUB files.
    public static var books: URL { root.appending(path: "Books") }
    /// Extracted-archive cache, one folder per book.
    public static var extracted: URL { root.appending(path: "Extracted") }
    /// Cached cover images.
    public static var covers: URL { root.appending(path: "Covers") }

    public static var libraryFile: URL { root.appending(path: "library.json") }
    public static var bookmarksFile: URL { root.appending(path: "bookmarks.json") }
    public static var pronunciationsFile: URL { root.appending(path: "pronunciations.json") }

    public static func ensureDirectoriesExist() {
        for url in [root, books, extracted, covers] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}
