import AppIntents

/// The App Shortcuts Siri, Spotlight and the Action button offer without setting anything up. Ten is the most an app may have.
/// Phrases are spoken in each language as written in `AppShortcuts.strings`; every one names the app.
/// No phrase takes a saved work or a folder: words a phrase can take are handed to Siri ahead of time, and the library stays out of that.
struct TEGNALShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueReadingIntent(), phrases: [
            "Continue reading in \(.applicationName)",
            "Resume my comic in \(.applicationName)",
        ], shortTitle: "Continue Reading", systemImageName: "book.pages")
        AppShortcut(intent: OpenViewingModeIntent(), phrases: [
            "Open \(\.$mode) in \(.applicationName)",
            "Open viewing mode in \(.applicationName)",
            "Show my library in \(.applicationName)",
        ], shortTitle: "Viewing Mode", systemImageName: "photo.on.rectangle")
        AppShortcut(intent: OpenLibraryTabIntent(), phrases: [
            "Show \(\.$tab) in \(.applicationName)",
            "Open \(\.$tab) in \(.applicationName)",
        ], shortTitle: "Open Tab", systemImageName: "folder")
        AppShortcut(intent: FindSavedWorksIntent(), phrases: [
            "Search my library in \(.applicationName)",
            "Find a saved work in \(.applicationName)",
        ], shortTitle: "Search Library", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenLearningModeIntent(), phrases: [
            "Open learning mode in \(.applicationName)",
            "Start learning in \(.applicationName)",
        ], shortTitle: "Learning Mode", systemImageName: "graduationcap")
        AppShortcut(intent: ContinueLessonIntent(), phrases: [
            "Continue my lesson in \(.applicationName)",
            "Play the next card in \(.applicationName)",
        ], shortTitle: "Continue Lesson", systemImageName: "rectangle.stack")
        AppShortcut(intent: OpenLabPlaceIntent(), phrases: [
            "Open the \(\.$place) in \(.applicationName)",
            "Show the \(\.$place) in \(.applicationName)",
        ], shortTitle: "AI Lab Tab", systemImageName: "doc.text")
        AppShortcut(intent: GemBalanceIntent(), phrases: [
            "How many gems do I have in \(.applicationName)",
            "Check my gems in \(.applicationName)",
        ], shortTitle: "Gem Balance", systemImageName: "diamond")
        AppShortcut(intent: NextLessonIntent(), phrases: [
            "What's my next lesson in \(.applicationName)",
            "What should I learn next in \(.applicationName)",
        ], shortTitle: "Next Lesson", systemImageName: "arrow.forward.circle")
        AppShortcut(intent: OpenSettingsPageIntent(), phrases: [
            "Open \(\.$page) settings in \(.applicationName)",
            "Open \(.applicationName) settings",
        ], shortTitle: "Settings", systemImageName: "gearshape")
    }
}
