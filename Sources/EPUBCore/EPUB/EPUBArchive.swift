import Foundation
import ZIPFoundation

/// Extracts an .epub (zip) archive to a directory and answers path queries.
public struct EPUBArchive: Sendable {
    public let epubURL: URL
    public let extractedRoot: URL

    /// Extracts `epubURL` into `destination` (skipped when already extracted).
    public init(epubURL: URL, destination: URL) throws {
        self.epubURL = epubURL

        guard epubURL.pathExtension.lowercased() == "epub" else {
            throw EPUBError.notAnEPUB(epubURL.pathExtension)
        }
        guard FileManager.default.fileExists(atPath: epubURL.path) else {
            throw EPUBError.fileMissing(epubURL.path)
        }

        self.extractedRoot = destination
        let marker = destination.appending(path: ".extracted")
        if !FileManager.default.fileExists(atPath: marker.path) {
            // Re-extract from scratch so a previously interrupted extraction
            // can't leave a half-populated cache behind.
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            do {
                try FileManager.default.unzipItem(at: epubURL, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw EPUBError.unreadableArchive
            }
            FileManager.default.createFile(atPath: marker.path, contents: nil)
        }
    }

    /// Returns the file URL for an archive-relative path, decoding percent escapes.
    public func url(forArchivePath path: String) -> URL {
        let decoded = path.removingPercentEncoding ?? path
        return extractedRoot.appending(path: decoded)
    }

    public func data(forArchivePath path: String) -> Data? {
        try? Data(contentsOf: url(forArchivePath: path))
    }
}
