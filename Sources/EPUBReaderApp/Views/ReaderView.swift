import EPUBCore
import SwiftUI

struct ReaderView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerModel.self) private var player
    @Environment(UIState.self) private var uiState

    @State private var sidebarVisibility = NavigationSplitViewVisibility.automatic

    var body: some View {
        @Bindable var uiState = uiState
        if let openBook = appModel.openBook {
            NavigationSplitView(columnVisibility: $sidebarVisibility) {
                TOCSidebar(openBook: openBook)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
            } detail: {
                ReaderContentView(openBook: openBook)
                    .safeAreaInset(edge: .bottom) {
                        PlaybackBar(openBook: openBook)
                    }
            }
            .navigationTitle(openBook.record.title)
            // Reader text scrolls beneath the title bar; without an explicit
            // toolbar background it bleeds through the window title.
            .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
            .focusedSceneValue(\.readerCommands, ReaderCommandContext(
                player: player,
                uiState: uiState,
                settings: settings,
                plainKeysActive: !uiState.textEntryActive && !uiState.showingSearch && !uiState.showingPronunciationSheet,
                isPlaying: player.isPlaying
            ))
            .toolbar { readerToolbar }
            .sheet(isPresented: $uiState.showingSearch) {
                SearchSheet(openBook: openBook)
            }
            .sheet(isPresented: $uiState.showingPronunciationSheet) {
                PronunciationSheet(openBook: openBook)
            }
            .task(id: openBook.record.id) {
                player.startSession(appModel: appModel, openBook: openBook, settings: settings)
            }
            .onDisappear {
                player.endSession()
            }
            .onChange(of: settings.skipSettings) {
                player.speechContentDidChange()
            }
            .onChange(of: settings.speechRate) {
                player.rateDidChange()
            }
            .onChange(of: settings.voiceIdentifier) {
                player.voiceDidChange()
            }
        }
    }

    @ToolbarContentBuilder
    private var readerToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button("Library", systemImage: "books.vertical", action: backToLibrary)
                .help("Back to Library")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            BookmarksMenu()
            Button("Find in Book", systemImage: "magnifyingglass") {
                uiState.showingSearch = true
            }
            .help("Find in book (⌘F)")
            Button("Add Pronunciation", systemImage: "waveform.badge.plus") {
                uiState.showingPronunciationSheet = true
            }
            .help("Add a pronunciation rule")
        }
    }

    private func backToLibrary() {
        player.endSession()
        appModel.closeBook()
    }
}

struct TOCSidebar: View {
    let openBook: OpenBook
    @Environment(PlayerModel.self) private var player

    private var currentChapterIndex: Int? {
        player.currentPosition?.chapterIndex
    }

    var body: some View {
        List {
            Section("Contents") {
                if openBook.parsed.tableOfContents.isEmpty {
                    // No nav document: fall back to spine chapters.
                    ForEach(openBook.parsed.chapters, id: \.index) { chapter in
                        chapterRow(title: chapter.title, depth: 0, chapterIndex: chapter.index, fragment: nil)
                    }
                } else {
                    ForEach(openBook.parsed.tableOfContents) { entry in
                        chapterRow(title: entry.title, depth: entry.depth, chapterIndex: entry.chapterIndex, fragment: entry.fragment)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            if player.state != .stopped {
                // A real bar, not a floating label: without a background this
                // rendered directly over the bottom TOC rows.
                VStack(spacing: 0) {
                    Divider()
                    Button("Return to Playback", systemImage: "waveform", action: player.revealCurrentPosition)
                        .buttonStyle(.borderless)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                }
                .background(.bar)
            }
        }
    }

    @ViewBuilder
    private func chapterRow(title: String, depth: Int, chapterIndex: Int?, fragment: String?) -> some View {
        let isCurrent = chapterIndex != nil && chapterIndex == currentChapterIndex && fragment == nil
        Button {
            if let chapterIndex {
                player.jumpToChapter(chapterIndex, fragment: fragment)
            }
        } label: {
            HStack(spacing: 6) {
                if isCurrent {
                    Image(systemName: "waveform")
                        .foregroundStyle(.tint)
                        .accessibilityLabel("Currently playing")
                }
                Text(title)
                    .lineLimit(2)
                    .fontWeight(isCurrent ? .semibold : .regular)
            }
            .padding(.leading, Double(depth) * 14)
        }
        .buttonStyle(.plain)
        .disabled(chapterIndex == nil)
        .foregroundStyle(chapterIndex == nil ? .secondary : .primary)
    }
}
