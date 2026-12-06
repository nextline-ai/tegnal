import XCTest

/// Settings lists pages at its top level, as the system Settings app does. A test asks for a row
/// by its identifier, and this opens the page that holds it first, from wherever in Settings it is.
extension XCUIApplication {
    /// The page each row lives on; rows that are themselves top-level pages name that page.
    static let settingsPages: [String: String] = {
        var pages: [String: String] = [:]
        let rows: [String: [String]] = [
            "browsing": ["settings.embeddedBrowser", "settings.mangaInfoBeforeReading", "settings.groupsArtists", "booru.groupsArtists", "settings.groupsUnknownArtists", "booru.groupsUnknownArtists", "settings.thumbnailGestures", "booru.thumbnailGestures",
                         "booru.browserToggle", "booru.blacklistLink", "manga.defaultTagsSettings", "settings.mangaLanguageExceptions",
                         "settings.rememberHistory", "settings.historyRetention", "settings.recentWorks", "settings.recentWorksInSaved"],
            "appearance": ["settings.gridColumns", "settings.folderColumns", "settings.noGridPadding", "settings.showMangaTitles",
                           "settings.showMangaArtists", "settings.showMangaCategories", "settings.previewColumns", "settings.previewRows", "settings.thumbnailQuality"],
            "language": ["settings.appLanguage", "settings.translationLanguage", "settings.preferredLanguage", "settings.artistLanguage", "settings.tagLanguage",
                         // The viewers' translation options moved here from the viewer's settings.
                         "settings.cloudTranslationSwitch", "reader.settings.continuousTranslation", "reader.settings.cloudTranslation", "reader.settings.comicText",
                         "reader.settings.translationEffects", "reader.settings.translationBackground", "reader.settings.translationOpacity"],
            "library": ["settings.libraryManagement", "booru.libraryManagement", "settings.downloads", "booru.downloadsLink", "settings.imageCache",
                        "settings.clearCache", "settings.defaultFolder", "settings.folderRules", "booru.folderRules", "settings.duplicates"],
            "start": ["booru.safeMode", "settings.startInStudyMode", "settings.startInViewingMode", "settings.enterStudyMode"],
            "help": ["settings.onboarding", "settings.privacyPolicyRow", "settings.shortcuts", "settings.reset"],
        ]
        for (page, ids) in rows { for id in ids { pages[id] = page } }
        return pages
    }()
    /// Rows on the top level itself: the developer section, last.
    static let settingsTopRows: Set<String> = ["developer.logo", "developer.website", "developer.email", "developer.community", "developer.github",
                                               "developer.publisher", "settings.creator"]
    /// Rows that used to sit in the list and are now top-level pages themselves.
    static let settingsPageRows = ["settings.addons": "addons", "settings.privacy": "privacy", "settings.taste": "taste",
                                   "settings.reader": "viewer", "booru.readerSettings": "viewer"]

    private func any(_ id: String) -> XCUIElement { descendants(matching: .any).matching(identifier: id).firstMatch }

    /// Whether the Settings tab shows its top level, with the page rows.
    var showsSettingsTop: Bool {
        descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'settings.category.'")).firstMatch.exists
    }

    /// Returns to Settings' top level from one of its pages.
    func openSettingsTop() {
        for _ in 0..<4 where !showsSettingsTop {
            let back = navigationBars.buttons.element(boundBy: 0)
            guard back.exists else { break }
            back.tap()
        }
    }

    /// Whether a row can be tapped where it is: hittable, and clear of what is pinned over the list — the navigation
    /// bar with the search field, the Import Data reminder under it, and the tab bar. XCUITest calls a row hittable
    /// while it is under them, and a tap there lands on them instead: on the reminder, it opened the import sheet.
    func isClear(_ element: XCUIElement) -> Bool {
        guard element.exists, element.isHittable else { return false }
        var top: CGFloat = 0
        let bar = navigationBars.firstMatch
        if bar.exists { top = bar.frame.maxY }
        let reminder = any("importReminder.open")
        if reminder.exists && reminder.isHittable { top = max(top, reminder.frame.maxY) }
        let tabBar = tabBars.firstMatch
        let bottom = tabBar.exists && tabBar.frame.minY > top ? tabBar.frame.minY : frame.maxY
        let row = element.frame
        return row.minY >= top && row.maxY <= bottom
    }

    /// Scrolls the list a short way without momentum, so a row cannot jump from under the tab bar to under the
    /// pinned header in one step, as a swipe can on a shorter phone. `up` moves the content up, as `swipeUp()`.
    func scrollSettings(up: Bool) {
        let low = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        let high = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        (up ? low : high).press(forDuration: 0.05, thenDragTo: up ? high : low, withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    /// Scrolls until [element] is clear, first down the list and then back up.
    /// (A `for … where` loop would check every remaining step after the row is clear, a second or more each.)
    private func scrollClear(_ element: XCUIElement) {
        var steps = 0
        while !isClear(element) && steps < 40 {
            scrollSettings(up: steps < 15)
            steps += 1
        }
    }

    /// Opens a top-level Settings page, such as "viewer" or "help".
    func openSettingsPage(_ page: String) {
        let row = any("settings.category." + page)
        if !row.exists || !row.isHittable { openSettingsTop() }
        scrollClear(row)
        XCTAssertTrue(isClear(row), "Missing Settings page: " + page)
        row.tap()
        _ = any("settings.page." + page).waitForExistence(timeout: 3)
    }

    /// A Settings row, after opening the page that holds it and scrolling it into view.
    func settingsRow(_ id: String) -> XCUIElement {
        if let page = Self.settingsPageRows[id] {
            openSettingsTop()
            let row = any("settings.category." + page)
            scrollClear(row)
            return row
        }
        let row = any(id)
        if isClear(row) { return row }
        if Self.settingsTopRows.contains(id) { openSettingsTop() }
        if let page = Self.settingsPages[id], !any("settings.page." + page).exists { openSettingsPage(page) }
        scrollClear(row)
        XCTAssertTrue(isClear(row), "Missing Settings row: " + id)
        return row
    }
}
