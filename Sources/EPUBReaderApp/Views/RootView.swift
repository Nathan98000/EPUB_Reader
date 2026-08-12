import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player

    var body: some View {
        @Bindable var appModel = appModel
        Group {
            content
        }
        .task {
            // Developer/testing hooks: open a book on launch
            // (--open-first-book or --open-book=<title substring>), optionally
            // running the automated playback self-test.
            let openArg = CommandLine.arguments
                .first { $0.hasPrefix("--open-book=") }?
                .replacing("--open-book=", with: "")
            if appModel.openBook == nil {
                if let openArg,
                   let match = appModel.books.first(where: { $0.title.localizedStandardContains(openArg) }) {
                    await appModel.open(match)
                } else if CommandLine.arguments.contains("--open-first-book"),
                          let first = appModel.books.first {
                    await appModel.open(first)
                }
            }
            if CommandLine.arguments.contains("--self-test") {
                await SelfTestRunner.run(appModel: appModel, settings: settings, player: player)
            }
            if CommandLine.arguments.contains("--auto-play") {
                try? await Task.sleep(for: .seconds(2))
                player.play()
            }
        }
    }

    private var content: some View {
        @Bindable var appModel = appModel
        return Group {
            if appModel.openBook != nil {
                ReaderView()
                    .transition(.opacity)
            } else {
                LibraryView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: appModel.openBook == nil)
        .alert(
            "EPUB Reader",
            isPresented: Binding(
                get: { appModel.notice != nil },
                set: { if !$0 { appModel.notice = nil } }
            )
        ) {
            Button("OK") { appModel.notice = nil }
        } message: {
            Text(appModel.notice ?? "")
        }
    }
}
