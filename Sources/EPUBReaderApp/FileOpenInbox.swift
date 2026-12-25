import Foundation

/// Hands files opened from Finder to the UI, holding any that arrive while
/// the app is still launching and has no window yet.
final class FileOpenInbox {
    private var waiting: [URL] = []
    private var handler: (([URL]) -> Void)?

    func receive(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let handler {
            handler(urls)
        } else {
            waiting += urls
        }
    }

    func connect(_ handler: @escaping ([URL]) -> Void) {
        self.handler = handler
        let urls = waiting
        waiting = []
        receive(urls)
    }
}
