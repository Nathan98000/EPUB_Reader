import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var appModel = appModel
        Group {
            content
        }
        .task {
            // Developer/testing hook: open the most recent book on launch.
            if CommandLine.arguments.contains("--open-first-book"),
               appModel.openBook == nil,
               let first = appModel.books.first {
                await appModel.open(first)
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
