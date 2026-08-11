import Foundation

/// User-presentable errors thrown while importing or opening an EPUB.
public enum EPUBError: LocalizedError, Sendable {
    case notAnEPUB(String)
    case unreadableArchive
    case missingContainer
    case missingPackageDocument(String)
    case emptySpine
    case fileMissing(String)

    public var errorDescription: String? {
        switch self {
        case .notAnEPUB(let ext):
            "This file isn't an EPUB (it has the extension “.\(ext)”). Only .epub files are supported. Your file was not modified."
        case .unreadableArchive:
            "The EPUB archive couldn't be opened. The file may be corrupt or incomplete. Your original file was not modified."
        case .missingContainer:
            "The EPUB is missing its container declaration (META-INF/container.xml), so its contents can't be located."
        case .missingPackageDocument(let path):
            "The EPUB's package document (\(path)) is missing or unreadable, so the book structure can't be determined."
        case .emptySpine:
            "The EPUB declares no readable content. There is nothing to display or read aloud."
        case .fileMissing(let path):
            "The book file could not be found at \(path). It may have been moved or deleted. You can re-import it from its new location."
        }
    }
}
