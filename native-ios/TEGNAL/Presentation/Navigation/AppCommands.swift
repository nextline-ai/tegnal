import SwiftUI

/// Menu commands and their keyboard shortcuts: the Mac's menu bar, and the list an iPad shows while ⌘ is held
/// (docs/plans/large-screen.md, phase 3). They reach the library the way Siri does (`SiriNavigator`), so each works
/// from the home scene and learning mode as well.
struct AppCommands: Commands {
    let env: AppEnvironment

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(L10n.text("Settings…")) { open(tab: .settings) }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandMenu(L10n.text("Go")) {
            Button(L10n.text("Saved")) { open(tab: .folders) }.keyboardShortcut("1", modifiers: .command)
            Button(L10n.text("Explore")) { open(tab: .works) }.keyboardShortcut("2", modifiers: .command)
            Button(L10n.text("Tags")) { open(tab: .artists) }.keyboardShortcut("3", modifiers: .command)
            Button(L10n.text("Smart")) { open(tab: .insights) }.keyboardShortcut("4", modifiers: .command)
            Divider()
            // In the order of the mode switch, left to right.
            ForEach(AppMode.allCases) { mode in
                Button(mode.title) { open(mode: mode) }
                    .keyboardShortcut(KeyEquivalent(Character(String(mode.order + 1))), modifiers: [.command, .option])
            }
            Button(L10n.text("Learning Mode")) { Task { await SiriNavigator.shared.showLearning() } }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Divider()
            Button(L10n.text("Search")) {
                open(tab: .works)
                // After the tab shows, so its field is there to take the keyboard.
                Task { try? await Task.sleep(for: .milliseconds(350)); AppCommandRequests.shared.search += 1 }
            }.keyboardShortcut("f", modifiers: .command)
        }
    }

    @MainActor private func open(tab: AppTab? = nil, mode: AppMode? = nil) {
        Task { await SiriNavigator.shared.showLibrary(env: env, mode: mode, tab: tab) }
    }
}

/// Requests a menu command makes of whatever screen is showing; a screen that can answer one watches its count.
@MainActor @Observable final class AppCommandRequests {
    static let shared = AppCommandRequests()
    /// ⌘F: the search field of the showing Explore takes the keyboard.
    var search = 0
}

extension View {
    /// Puts the keyboard in this search field when ⌘F is pressed while it is on screen.
    func focusesOnSearchCommand(_ focused: FocusState<Bool>.Binding) -> some View {
        modifier(SearchCommandFocus(focused: focused))
    }
}

private struct SearchCommandFocus: ViewModifier {
    var focused: FocusState<Bool>.Binding
    @State private var onScreen = false
    func body(content: Content) -> some View {
        content
            // A library kept alive behind another mode or tab must not take the keyboard from the one showing.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                onScreen = frame.width > 0 && frame.height > 0 && frame.maxY > 0 && frame.minX >= 0 && frame.minX < ReaderLayout.windowSize.width
            }
            .onChange(of: AppCommandRequests.shared.search) { _, _ in
                if onScreen { focused.wrappedValue = true }
            }
    }
}

extension View {
    /// On iPad and Mac, a work's card can be dragged out as its page's link: into Safari, Notes, a message,
    /// or another TEGNAL window's Explore. A work from a folder on this device has no page and stays put.
    /// Not on iPhone, where holding the card keeps meaning its menu.
    @ViewBuilder func draggableWorkLink(_ galleryId: Int64) -> some View {
        if UIDevice.current.userInterfaceIdiom != .phone, !LocalFolders.isWorkID(galleryId),
           let url = URL(string: MangaUrls.galleryUrl(for: galleryId)) {
            draggable(url)
        } else {
            self
        }
    }
}
