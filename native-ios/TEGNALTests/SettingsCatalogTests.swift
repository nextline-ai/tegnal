import XCTest
@testable import TEGNAL

/// Settings' pages and search.
@MainActor final class SettingsCatalogTests: XCTestCase {
    private var language = ""
    override func setUp() { super.setUp(); language = L10n.appLanguage }
    override func tearDown() { L10n.appLanguage = language; super.tearDown() }

    private func environment() throws -> (AppEnvironment, () -> Void) {
        let name = "settings-catalog-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let env = AppEnvironment(database: try .inMemory(), browserPreferences: defaults)
        return (env, { defaults.removePersistentDomain(forName: name) })
    }

    func testEachModeListsEverySettingOnceAndEveryPageHasSomethingToFind() {
        for (booru, video) in [(false, false), (true, false), (true, true)] {
            let items = SettingsCatalog.items(booru: booru, video: video)
            XCTAssertEqual(Set(items.map(\.id)).count, items.count, "ids are unique, booru: \(booru), video: \(video)")
            XCTAssertEqual(Set(items.map(\.category)), Set(SettingsCategory.shown(video: video)), "search finds only this mode's pages, video: \(video)")
            for category in SettingsCategory.shown(video: video) {
                XCTAssertTrue(items.contains { $0.category == category && $0.listed }, "\(category) has a setting search finds, booru: \(booru), video: \(video)")
            }
        }
        XCTAssertEqual(Set(SettingsCategory.groups.joined() + [.addons, .playback, .usage]), Set(SettingsCategory.allCases), "every page is on the top level once; Add-ons sits with the website, Video Playback is video mode's, Usage tops every mode's")
        XCTAssertEqual(SettingsCategory.groups.joined().count + 3, SettingsCategory.allCases.count)
        XCTAssertEqual(Set(SettingsCategory.shown(video: false)).count, SettingsCategory.shown(video: false).count)
        XCTAssertEqual(SettingsCategory.groups.first?.first, .browsing, "what changes the most comes first")
    }

    func testSearchMatchesTitlesPagesAndKeywordsInTheAppLanguage() {
        L10n.appLanguage = "en"
        let comics = SettingsCatalog.items(booru: false)
        XCTAssertEqual(SettingsCatalog.search("right to left", in: comics).first?.id, "reader.rtl")
        XCTAssertTrue(SettingsCatalog.search("dark", in: comics).contains { $0.id == "appearance.theme" }, "keywords find the theme")
        XCTAssertTrue(SettingsCatalog.search("viewer", in: comics).allSatisfy { $0.category == .viewer || $0.title.localizedCaseInsensitiveContains("viewer") })
        XCTAssertTrue(SettingsCatalog.search("   ", in: comics).isEmpty)
        XCTAssertFalse(SettingsCatalog.search("default tags", in: comics).contains { ["search.showHiddenTags", "search.stopRequiringTags"].contains($0.id) }, "assistant-only controls stay out of search")
        XCTAssertTrue(SettingsCatalog.search("block", in: comics).contains { $0.id == "search.hideTags" })
        XCTAssertTrue(SettingsCatalog.search("blacklist", in: SettingsCatalog.items(booru: true)).contains { $0.id == "browse.blacklist" })

        L10n.appLanguage = "ko"
        let korean = SettingsCatalog.items(booru: false)
        XCTAssertTrue(SettingsCatalog.search("오른쪽", in: korean).contains { $0.id == "reader.rtl" })
        XCTAssertTrue(SettingsCatalog.search("화면테마", in: korean).contains { $0.id == "appearance.theme" }, "words typed without the title's spaces match")
        XCTAssertTrue(SettingsCatalog.search("right to left", in: korean).contains { $0.id == "reader.rtl" }, "English titles match in every language")
    }

    func testImageQualityPickersReplaceTheOldSwitchesInSearch() throws {
        L10n.appLanguage = "en"
        let images = SettingsCatalog.items(booru: true)
        XCTAssertFalse(images.contains { ["reader.original", "reader.reducedData"].contains($0.id) })
        for word in ["image quality", "original", "reduce"] {
            XCTAssertTrue(SettingsCatalog.search(word, in: images).contains { $0.id == "reader.imageQuality" }, word)
        }
        XCTAssertTrue(SettingsCatalog.search("thumbnail quality", in: images).contains { $0.id == "appearance.thumbnailQuality" })
        XCTAssertFalse(SettingsCatalog.items(booru: false).contains { $0.id == "reader.imageQuality" || $0.id == "appearance.thumbnailQuality" }, "comics mode has neither")
        let viewer = try XCTUnwrap(images.first { $0.id == "reader.imageQuality" }?.control)
        XCTAssertEqual(viewer.normalized("Highest"), "highest")
        XCTAssertEqual(viewer.normalized("original"), "original")
        let grid = try XCTUnwrap(images.first { $0.id == "appearance.thumbnailQuality" }?.control)
        XCTAssertEqual(grid.normalized("high"), "high")
        XCTAssertNil(grid.normalized("original"), "the grid offers every level but Original, as Boorusama's does")
        L10n.appLanguage = "ko"
        XCTAssertTrue(SettingsCatalog.search("화질", in: SettingsCatalog.items(booru: true)).contains { $0.id == "reader.imageQuality" })
    }

    /// Group Works by Artist is on Explore & Search in comics and image mode, on by default, each
    /// mode switching only its own Explore; video Explore never groups, so video mode has none.
    func testGroupWorksByArtistIsFoundAndOnByDefaultInEachMode() throws {
        L10n.appLanguage = "en"
        let (env, cleanup) = try environment(); defer { cleanup() }
        for booru in [false, true] {
            let items = SettingsCatalog.items(booru: booru)
            let item = try XCTUnwrap(items.first { $0.id == "browse.groupsArtists" })
            XCTAssertEqual(item.category, .browsing)
            XCTAssertTrue(SettingsCatalog.search("group works", in: items).contains { $0.id == item.id })
            XCTAssertTrue(SettingsCatalog.search("artist", in: items).contains { $0.id == item.id })
            let store = booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults
            let key = booru ? AuthorRuns.booruPreferenceKey : AuthorRuns.preferenceKey
            let earlier = store.object(forKey: key)
            defer { store.set(earlier, forKey: key) }
            store.removeObject(forKey: key)
            let control = try XCTUnwrap(item.control)
            XCTAssertEqual(control.get(env), "on", "on by default, booru: \(booru)")
            control.set(env, "off")
            XCTAssertFalse(AuthorRuns.isOn(booru: booru))
            XCTAssertTrue(AuthorRuns.isOn(booru: !booru), "the other mode keeps its own")
            // Group Unknown Artists Together: beside it, off by default.
            let unknown = try XCTUnwrap(items.first { $0.id == "browse.groupsUnknownArtists" })
            XCTAssertEqual(unknown.category, .browsing)
            XCTAssertTrue(SettingsCatalog.search("unknown artist", in: items).contains { $0.id == unknown.id })
            let unknownKey = booru ? AuthorRuns.booruUnknownPreferenceKey : AuthorRuns.unknownPreferenceKey
            let earlierUnknown = store.object(forKey: unknownKey)
            defer { store.set(earlierUnknown, forKey: unknownKey) }
            store.removeObject(forKey: unknownKey)
            let unknownControl = try XCTUnwrap(unknown.control)
            XCTAssertEqual(unknownControl.get(env), "off", "off by default, booru: \(booru)")
            unknownControl.set(env, "on")
            XCTAssertTrue(AuthorRuns.groupsUnknown(booru: booru))
            XCTAssertFalse(AuthorRuns.groupsUnknown(booru: !booru), "the other mode keeps its own")
            env.resetModeSettings(booru: booru)
            XCTAssertFalse(AuthorRuns.groupsUnknown(booru: booru), "Reset Settings to Defaults turns it off")
            XCTAssertTrue(AuthorRuns.isOn(booru: booru), "and Group Works by Artist on")
        }
        XCTAssertFalse(SettingsCatalog.items(booru: true, video: true).contains { ["browse.groupsArtists", "browse.groupsUnknownArtists"].contains($0.id) })
        L10n.appLanguage = "ko"
        XCTAssertTrue(SettingsCatalog.search("작가별", in: SettingsCatalog.items(booru: false)).contains { $0.id == "browse.groupsArtists" })
        XCTAssertTrue(SettingsCatalog.search("작가 미상", in: SettingsCatalog.items(booru: false)).contains { $0.id == "browse.groupsUnknownArtists" })
    }

    func testControlsAcceptOnlyValuesTheyAllow() {
        let items = Dictionary(uniqueKeysWithValues: SettingsCatalog.items(booru: false).map { ($0.id, $0) })
        let rtl = try! XCTUnwrap(items["reader.rtl"]?.control)
        XCTAssertEqual(rtl.normalized("TRUE"), "on")
        XCTAssertEqual(rtl.normalized(" off "), "off")
        XCTAssertNil(rtl.normalized("maybe"))
        let mode = try! XCTUnwrap(items["reader.mode"]?.control)
        XCTAssertEqual(mode.normalized("Continuous"), "continuous")
        XCTAssertNil(mode.normalized("sideways"))
        let dimming = try! XCTUnwrap(items["reader.dimming"]?.control)
        XCTAssertEqual(dimming.normalized("30"), "30")
        XCTAssertNil(dimming.normalized("90"))
        let excluded = try! XCTUnwrap(items["search.hideTags"]?.control)
        XCTAssertEqual(excluded.normalized(" -male:males_only, artist:someone "), "male:males_only artist:someone")
        XCTAssertNil(excluded.normalized(" , "))
    }

    func testStrongNetworkSecurityHasOneSwitchPerModeFoundUnderItsNameAndTheOldOne() throws {
        let keys = [NetworkBypass.legacyKey] + NetworkBypass.Mode.allCases.map(NetworkBypass.key)
        let saved = keys.map { ContentPreferences.defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { ContentPreferences.defaults.set(value, forKey: key) }; NetworkBypass.applyStored() }
        let (env, cleanUp) = try environment()
        defer { cleanUp() }

        L10n.appLanguage = "ko"
        let items = SettingsCatalog.items(booru: true)
        let switches = items.filter { $0.id.hasPrefix("network.bypass.") }
        XCTAssertEqual(switches.map(\.id), ["network.bypass.image", "network.bypass.comics", "network.bypass.video"])
        XCTAssertTrue(switches.allSatisfy { $0.category == .network && $0.control != nil })
        XCTAssertEqual(switches.first?.title, "강력한 네트워크 보안 · 이미지 모드")
        XCTAssertEqual(SettingsCatalog.search("강력한 네트워크 보안", in: items).filter { $0.id.hasPrefix("network.bypass.") }.count, 3)
        XCTAssertTrue(SettingsCatalog.search("bypass", in: items).contains { $0.id == "network.bypass.image" }, "the old name still finds it")
        XCTAssertFalse(items.contains { $0.title.contains("우회") && $0.id.hasPrefix("network.") }, "the old name is gone from titles")

        let image = try XCTUnwrap(switches.first?.control)
        image.set(env, "off")
        XCTAssertFalse(NetworkBypass.isOn(.image))
        XCTAssertTrue(NetworkBypass.isOn(.comics) == ((saved[2] as? Bool) ?? (saved[0] as? Bool) ?? true), "only image mode's switch moved")
        XCTAssertEqual(image.get(env), "off")
        image.set(env, "on")
        XCTAssertTrue(NetworkBypass.isOn(.image))
    }

    /// The viewers' translation options live on Language & Translation (they left the viewer's settings), with the Claude
    /// AI Translation switch, on by default, in both comics and image mode; video mode has neither.
    func testTranslationSettingsAreOnLanguageAndTranslationWithTheClaudeSwitch() throws {
        let comics = SettingsCatalog.items(booru: false), images = SettingsCatalog.items(booru: true), video = SettingsCatalog.items(booru: true, video: true)
        for items in [comics, images] {
            let item = try XCTUnwrap(items.first { $0.id == "translation.cloud" })
            XCTAssertEqual(item.category, .language)
            XCTAssertEqual(item.titleKey, "Claude AI Translation")
            for id in ["translation.ai", "translation.comicText", "language.translation"] {
                XCTAssertEqual(items.first { $0.id == id }?.category, .language, id)
            }
            XCTAssertFalse(items.contains { $0.category == .viewer && ($0.id.lowercased().contains("translation") || $0.keywords.contains("translate")) },
                           "the viewer's page no longer holds translation")
        }
        XCTAssertEqual(comics.first { $0.id == "translation.method" }?.category, ReaderTranslationSession.isSupported ? .language : nil)
        XCTAssertFalse(images.contains { $0.id == "translation.method" }, "image mode always uses AI translation")
        XCTAssertFalse(video.contains { $0.id.hasPrefix("translation.") }, "video mode only translates list titles")

        let store = ReaderPreferences.defaults
        let earlier = store.object(forKey: CloudTranslationSwitch.key)
        defer { store.set(earlier, forKey: CloudTranslationSwitch.key) }
        store.removeObject(forKey: CloudTranslationSwitch.key)
        let (env, cleanup) = try environment()
        defer { cleanup() }
        let control = try XCTUnwrap(comics.first { $0.id == "translation.cloud" }?.control)
        XCTAssertEqual(control.get(env), "on", "on by default: today's behaviour")
        XCTAssertTrue(CloudTranslationSwitch.isOn)
        control.set(env, "off")
        XCTAssertFalse(CloudTranslationSwitch.isOn)
        XCTAssertTrue(LibrarySyncAdapter.commonPreferences.contains(CloudTranslationSwitch.key), "the switch travels with the other translation settings")
        L10n.appLanguage = "en"
        XCTAssertTrue(SettingsCatalog.search("claude", in: comics).contains { $0.id == "translation.cloud" })
    }

    /// Explore's main feed opens on Recommended, Popular Today while Claude AI Translation is on (readers share pages and
    /// their translations); off, it opens on the reader's last choice there.
    func testExploreOpensOnTheSharedListUnlessClaudeTranslationIsOff() throws {
        let name = "explore-opening-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(ExploreOpening.current(defaults: defaults, cloudTranslation: true).language, GalleryQuery.recommended)
        XCTAssertEqual(ExploreOpening.current(defaults: defaults, cloudTranslation: false).sort, .popular, "nothing chosen yet: the usual opening")
        defaults.set("korean", forKey: ExploreOpening.languageKey)
        defaults.set(GallerySort.week.rawValue, forKey: ExploreOpening.sortKey)
        let on = ExploreOpening.current(defaults: defaults, cloudTranslation: true)
        XCTAssertEqual(on.language, GalleryQuery.recommended)
        XCTAssertEqual(on.sort, .popular, "Each website's best popular list, whatever was chosen last")
        let off = ExploreOpening.current(defaults: defaults, cloudTranslation: false)
        XCTAssertEqual(off.language, "korean")
        XCTAssertEqual(off.sort, .week)
        defaults.set("gone", forKey: ExploreOpening.sortKey)
        XCTAssertEqual(ExploreOpening.current(defaults: defaults, cloudTranslation: false).sort, .popular, "A sort this version does not know opens on Popular")
        defaults.set(GallerySort.popular.rawValue, forKey: ExploreOpening.sortKey)
        XCTAssertEqual(defaults.string(forKey: ExploreOpening.sortKey), "popular", "What an older version reads as an unknown sort, and opens on its default")
        XCTAssertEqual(ExploreOpening.current(defaults: defaults, cloudTranslation: false).sort, .popular)

        // The launch warmup asks for what the feed shows.
        let store = ReaderPreferences.defaults
        let saved = [CloudTranslationSwitch.key, ExploreOpening.languageKey, ExploreOpening.sortKey].map { ($0, store.object(forKey: $0)) }
        defer { for (key, value) in saved { store.set(value, forKey: key) } }
        let (env, cleanup) = try environment()
        defer { cleanup() }
        ExploreOpening.language = "english"
        ExploreOpening.sort = .latest
        CloudTranslationSwitch.isOn = true
        XCTAssertEqual(env.launchMangaQuery.language, GalleryQuery.recommended)
        XCTAssertEqual(env.launchMangaQuery.sort, .popular, "The warmup asks for the list Explore opens on")
        CloudTranslationSwitch.isOn = false
        XCTAssertEqual(env.launchMangaQuery.language, "english")
        XCTAssertEqual(env.launchMangaQuery.sort, .latest)
    }

    func testListTitleTranslationIsAComicsSettingOffByDefaultAndSkipsTitlesAlreadyInTheTarget() throws {
        let comics = SettingsCatalog.items(booru: false)
        let item = comics.first { $0.id == "language.feedTitles" }
        XCTAssertEqual(item != nil, FeedTitleTranslation.isSupported, "comics settings list the switch where Apple Translation runs")
        XCTAssertFalse(SettingsCatalog.items(booru: true).contains { $0.id == "language.feedTitles" }, "image mode's posts have no titles to translate")
        if let item, let control = item.control {
            let (env, cleanup) = try environment(); defer { cleanup() }
            let store = ReaderPreferences.defaults
            let earlier = store.object(forKey: FeedTitleTranslation.comicsKey)
            defer { store.set(earlier, forKey: FeedTitleTranslation.comicsKey) }
            store.removeObject(forKey: FeedTitleTranslation.comicsKey)
            XCTAssertEqual(control.get(env), "off")
            control.set(env, "on")
            XCTAssertTrue(store.bool(forKey: FeedTitleTranslation.comicsKey))
        }
        XCTAssertEqual(FeedTitleTranslation.source(of: "夏休みの思い出と海辺の約束", target: "ko"), "ja")
        XCTAssertNil(FeedTitleTranslation.source(of: "여름방학의 추억과 바닷가의 약속", target: "ko"), "a title already in the target stays")
        XCTAssertNil(FeedTitleTranslation.source(of: "여름방학의 추억과 바닷가의 약속", target: "ko-KR"), "regions do not matter")
        XCTAssertNil(FeedTitleTranslation.source(of: "  ", target: "ko"))
    }

    func testVideoSettingsAreVideoModesOwnApartFromImageMode() throws {
        L10n.appLanguage = "en"
        let video = SettingsCatalog.items(booru: true, video: true)
        let images = SettingsCatalog.items(booru: true)
        for id in ["browse.blacklist", "reader.imageQuality", "library.downloads", "taste", "addons", "appearance.fitThumbnails", "appearance.thumbnailQuality"] {
            XCTAssertTrue(images.contains { $0.id == id }, id)
            XCTAssertFalse(video.contains { $0.id == id }, "image mode's \(id) is not in video mode's list")
        }
        XCTAssertEqual(SettingsCatalog.search("picture in picture", in: video).first?.id, "playback.pip", "video mode's search finds its own playback options")
        XCTAssertTrue(SettingsCatalog.search("picture in picture", in: images).isEmpty, "and image mode's does not")
        XCTAssertFalse(SettingsCategory.shown(video: true).contains(.viewer))
        XCTAssertFalse(SettingsCategory.shown(video: false).contains(.playback))

        // Video titles are translated unless turned off, with video mode's own language.
        if let item = video.first(where: { $0.id == "language.feedTitles" }), let control = item.control {
            let (env, cleanup) = try environment(); defer { cleanup() }
            let store = FeedTitleTranslation.store(video: true)
            let earlier = store.object(forKey: FeedTitleTranslation.videoKey)
            defer { store.set(earlier, forKey: FeedTitleTranslation.videoKey) }
            store.removeObject(forKey: FeedTitleTranslation.videoKey)
            XCTAssertEqual(control.get(env), "on", "on by default")
            XCTAssertNotIdentical(store, ReaderPreferences.booruDefaults, "not image mode's store")
            XCTAssertNotEqual(FeedTitleTranslation.languageKey(video: true), "reader.translationLanguage")
        } else {
            XCTAssertFalse(FeedTitleTranslation.isSupported)
        }

        // Appearance and reset belong to video mode alone.
        let (env, cleanup) = try environment(); defer { cleanup() }
        env.mode = .booru
        env.appTheme = .light
        env.mode = .video
        env.appTheme = .system
        XCTAssertEqual(env.appTheme, .system)
        env.mode = .booru
        XCTAssertEqual(env.appTheme, .light, "video mode's theme does not change image mode's")
        env.mode = .video
        env.resetVideoSettings()
        XCTAssertEqual(env.appTheme, .dark)
        env.mode = .booru
        XCTAssertEqual(env.appTheme, .light, "video mode's reset leaves image mode's settings")
        XCTAssertNil(AddonMode(AppMode.video), "image add-ons do not rename video tags")
    }

    func testListTitleShowsTheOriginalUntilItsOwnTranslationArrives() {
        let state = FeedTitleState()
        XCTAssertEqual(state.shown("Summer Memories", target: nil), "Summer Memories", "off: always the original")
        XCTAssertEqual(state.shown("Summer Memories", target: "ko"), "Summer Memories", "nothing translated yet")
        XCTAssertNotEqual(FeedTitleState.id("A", target: "ko"), FeedTitleState.id("A", target: nil), "turning it on asks again")
    }
}

/// The Settings Assistant (settings-assistant.md): what the app sends Claude through the chat server, how it applies the
/// tools that come back, and what each failure says. The server is a stub: no model runs here.
@MainActor final class SettingsAssistantTests: XCTestCase {
    private var language = ""
    override func setUp() { super.setUp(); language = L10n.appLanguage; L10n.appLanguage = "en" }
    override func tearDown() { L10n.appLanguage = language; super.tearDown() }

    private func environment() throws -> AppEnvironment {
        let name = "settings-assistant-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return AppEnvironment(database: try .inMemory(), browserPreferences: defaults)
    }

    private func store(token: String? = "tok") -> (ChatStore, StubChatTransport) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SettingsAssistantTests-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let transport = StubChatTransport()
        let store = ChatStore(client: ChatClient(base: URL(string: "https://chat.test")!, transport: transport),
                              credentials: ChatMemoryCredentials(token: token), disk: ChatDisk(directory: folder), locale: { "en" })
        return (store, transport)
    }

    private static let comicsPages = SettingsCategory.shown(video: false)

    func testApplyChangesOnlyListedAllowedValuesAndTellsTheModelWhatHappened() throws {
        let env = try environment()
        env.gridColumns = 0
        env.defaultExcludedTags = "tag:a"
        let items = SettingsCatalog.items(booru: false)
        let tools: [ChatAssistTool] = [
            .changing([.init(id: "appearance.thumbnailSize", value: "5"), .init(id: "appearance.thumbnailSize", value: "2"),
                       .init(id: "search.hideTags", value: "male:males_only tag:a"), .init(id: "unknown.setting", value: "on"),
                       .init(id: "reader.mode", value: "sideways"), .init(id: "appearance.noSpacing", value: env.removesGridPadding ? "on" : "off"),
                       .init(id: "browse.recent", value: "on")]),
            .opening("viewer"),
        ]
        let result = SettingsAssistant.apply(tools, items: items, pages: Self.comicsPages, env: env)
        XCTAssertEqual(env.gridColumns, 2, "a setting named twice keeps the last value")
        XCTAssertEqual(env.defaultExcludedTags, "tag:a male:males_only", "tags join the list once")
        XCTAssertEqual(result.changes.map(\.itemID), ["appearance.thumbnailSize", "search.hideTags"], "unknown ids, disallowed values and unchanged settings are skipped")
        XCTAssertEqual(result.changes.first?.previous, "0")
        XCTAssertEqual(result.open, .viewer, "the page is offered alongside the changes")
        XCTAssertEqual(result.results.count, 2, "one result per tool, in order")
        let lines = result.results[0]
        XCTAssertTrue(lines.contains("appearance.thumbnailSize: changed from automatic to 5"))
        XCTAssertTrue(lines.contains("search.hideTags: changed from 1 tags to 2 tags"), "the model sees a tag list's size, never its tags")
        XCTAssertFalse(lines.contains("tag:a"))
        XCTAssertTrue(lines.contains("unknown.setting: no such setting"))
        XCTAssertTrue(lines.contains("reader.mode: \"sideways\" is not an allowed value"))
        XCTAssertTrue(lines.contains("appearance.noSpacing: already"))
        XCTAssertEqual(result.results[1], "a button that opens viewer is shown")
        XCTAssertEqual(result.notChanged.count, 3, "the unknown id, the disallowed value and the page-only setting")

        let remove = SettingsAssistant.apply([.changing([.init(id: "search.showHiddenTags", value: "tag:a")])], items: items, pages: Self.comicsPages, env: env)
        XCTAssertEqual(env.defaultExcludedTags, "male:males_only")
        XCTAssertEqual(remove.changes.count, 1)
        for change in (result.changes + remove.changes).reversed() { items.first { $0.id == change.itemID }?.control?.set(env, change.previous) }
        XCTAssertEqual(env.gridColumns, 0)
        XCTAssertEqual(env.defaultExcludedTags, "tag:a")

        let elsewhere = SettingsAssistant.apply([.opening("playback")], items: items, pages: Self.comicsPages, env: env)
        XCTAssertNil(elsewhere.open, "video mode's page is not in comics mode")
        XCTAssertEqual(elsewhere.results, ["no page playback in this mode"])
    }

    func testReplyNeverClaimsAChangeThatDidNotHappen() {
        var applied = SettingsAssistant.Applied()
        XCTAssertEqual(SettingsAssistant.reply(" Done. ", applied: applied), "Done.")
        XCTAssertEqual(SettingsAssistant.reply("", applied: applied), L10n.text("Nothing was changed. Try saying which setting and how."))
        applied.notChanged = ["Viewer Mode", "Viewer Mode", "x.y"]
        XCTAssertEqual(SettingsAssistant.reply("Switched it.", applied: applied), "Switched it.\n" + L10n.text("assistant.notChanged", "Viewer Mode, x.y"))
    }

    func testCatalogListsPagesAndAllowedValuesInTheAppLanguageAndValuesGoSeparately() throws {
        let env = try environment()
        env.appTheme = .light
        env.defaultExcludedTags = "secret:one secret:two"
        let items = SettingsCatalog.items(booru: false)
        L10n.appLanguage = "ko"
        let catalog = SettingsAssistant.catalog(SettingsCatalog.items(booru: false), pages: Self.comicsPages, mode: SettingsAssistant.mode(booru: false, video: false))
        let lines = catalog.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.first, "mode: comics")
        XCTAssertTrue(lines.contains("viewer = " + SettingsCategory.viewer.title), "pages by id and their names on screen")
        let theme = try XCTUnwrap(lines.first { $0.hasPrefix("appearance.theme |") })
        XCTAssertTrue(theme.contains("| " + L10n.text("Appearance") + " | Appearance"), "the name on screen, then the English name")
        XCTAssertTrue(theme.contains("light = "), "choices list the word the model sends and the name on screen")
        XCTAssertFalse(catalog.contains("now:"), "the values now are not in the cached list")
        XCTAssertTrue(lines.contains { $0.hasPrefix("browse.recent |") && $0.hasSuffix("| -") }, "a page-only item is listed without values")
        XCTAssertFalse(catalog.contains("secret:"))

        let values = SettingsAssistant.values(items, env: env).split(separator: "\n").map(String.init)
        XCTAssertTrue(values.contains("appearance.theme=light"))
        XCTAssertTrue(values.contains("search.hideTags=2 tags"), "the user's own tags never reach the model")
        XCTAssertFalse(values.contains { $0.hasPrefix("browse.recent=") })
        XCTAssertEqual(SettingsAssistant.mode(booru: true, video: true), "video")
        XCTAssertEqual(SettingsAssistant.mode(booru: true, video: false), "images")
    }

    /// One question, then the next: the answered turn goes back with its tools, and the new request carries what the app
    /// did with them (and that the user undid them).
    func testEachRequestCarriesTheAnsweredTurnsAndWhatTheAppDid() async throws {
        let env = try environment()
        env.appTheme = .dark
        var sent: [ChatAssistRequest] = []
        var answers: [ChatAssistAnswer] = [
            .init(text: "Switched to the light theme.", tools: [.changing([.init(id: "appearance.theme", value: "light")])], stop: "tool_use", cost: 3),
            .init(text: "You'll find that on the Viewer page.", tools: [.opening("viewer")], stop: "tool_use", cost: 3),
        ]
        let assistant = SettingsAssistant(send: { request in sent.append(request); return answers.removeFirst() }, onDevice: nil)

        await assistant.ask("  use the light theme  ", env: env, booru: false)
        XCTAssertEqual(env.appTheme, .light)
        let first = try XCTUnwrap(assistant.turns.first)
        XCTAssertFalse(first.pending)
        XCTAssertFalse(first.failed)
        XCTAssertEqual(first.reply, "Switched to the light theme.")
        XCTAssertEqual(first.changes.map(\.itemID), ["appearance.theme"])
        XCTAssertEqual(sent.first?.locale, L10n.language)
        XCTAssertEqual(sent.first?.messages, [.init(role: "user", text: "use the light theme")], "trimmed, and nothing before it")
        XCTAssertTrue(sent.first?.values.contains("appearance.theme=dark") == true, "the values before the change")

        assistant.undo(first.id, env: env, booru: false)
        XCTAssertEqual(env.appTheme, .dark)

        await assistant.ask("where is right to left?", env: env, booru: false)
        let second = try XCTUnwrap(sent.last)
        XCTAssertEqual(second.messages.map(\.role), ["user", "assistant", "user"])
        XCTAssertEqual(second.messages[1].text, "Switched to the light theme.")
        XCTAssertEqual(second.messages[1].tools, [.changing([.init(id: "appearance.theme", value: "light")])])
        XCTAssertEqual(second.messages[2].text, "where is right to left?")
        let results = try XCTUnwrap(second.messages[2].results)
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].hasPrefix("appearance.theme: changed from dark to light"))
        XCTAssertTrue(results[0].hasSuffix("then the user undid these changes"))
        XCTAssertEqual(assistant.turns.last?.open, .viewer)
        XCTAssertTrue(assistant.turns.last?.changes.isEmpty == true)
    }

    func testARefusalOrAFailureChangesNothingAndIsNotSentBack() async throws {
        let env = try environment()
        env.appTheme = .dark
        var sent: [ChatAssistRequest] = []
        var outcomes: [Result<ChatAssistAnswer, ChatError>] = [
            .success(.init(text: "", tools: [.changing([.init(id: "appearance.theme", value: "light")])], stop: "refusal", cost: 0)),
            .failure(.offline),
            .failure(.off),
        ]
        let assistant = SettingsAssistant(send: { request in sent.append(request); return try outcomes.removeFirst().get() }, onDevice: nil)
        await assistant.ask("something odd", env: env, booru: false)
        XCTAssertEqual(env.appTheme, .dark, "a refused answer's tools are never applied")
        XCTAssertEqual(assistant.turns.last?.reply, L10n.text("assistant.error.refused"))
        XCTAssertTrue(assistant.turns.last?.failed == true)
        await assistant.ask("again", env: env, booru: false)
        XCTAssertEqual(assistant.turns.last?.reply, L10n.text("chat.error.offline"))
        await assistant.ask("and again", env: env, booru: false)
        XCTAssertEqual(assistant.turns.last?.reply, L10n.text("assistant.error.off"))
        XCTAssertEqual(sent.last?.messages.count, 1, "failed and refused turns are not history")
        XCTAssertFalse(assistant.busy)
    }

    func testFailuresSayWhatHappenedAsTheChatDoes() {
        let reset = Date().addingTimeInterval(2 * 24 * 3600)
        let credits = ChatCredits(weekly: 50, weeklyLeft: 2, resetsAt: reset)
        XCTAssertEqual(SettingsAssistant.message(for: .credits, credits: credits),
                       L10n.text("chat.error.creditsLeft", 2.formatted()) + " " + L10n.text("chat.error.creditsReset", ChatCreditText.reset(reset)))
        XCTAssertEqual(SettingsAssistant.message(for: .credits, credits: nil), L10n.text("chat.error.credits"))
        XCTAssertEqual(SettingsAssistant.message(for: .offline, credits: nil), L10n.text("chat.error.offline"))
        XCTAssertEqual(SettingsAssistant.message(for: .budget, credits: nil), L10n.text("chat.error.budget"))
        XCTAssertEqual(SettingsAssistant.message(for: .closed, credits: nil), L10n.text("assistant.error.off"))
        XCTAssertEqual(SettingsAssistant.message(for: .upstream, credits: nil), L10n.text("chat.error.upstream"))
        XCTAssertEqual(ChatError.from(code: "off", status: 404), .off)
        for key in ["assistant.ask", "assistant.askQuery", "assistant.working", "assistant.footer", "assistant.creditsLeft", "assistant.notChanged", "assistant.error.refused", "assistant.error.off"] {
            for language in ["en", "ko", "ja"] {
                L10n.appLanguage = language
                XCTAssertNotEqual(L10n.text(key), key, "\(key) in \(language)")
            }
        }
    }

    /// The wire: `POST /v1/assist` with the device's token, the request as JSON, and the answer's credits shown at once.
    func testTheClientSendsTheRequestAndTheStoreShowsTheCreditsLeft() async throws {
        let (store, transport) = store()
        var seen: URLRequest?
        transport.respond = { request in
            seen = request
            return (200, #"{"text":"Done.","tools":[{"name":"change_settings","input":{"changes":[{"id":"reader.rtl","value":"on"}]}},{"name":"web_search","input":{}},{"name":"open_page","input":{"page":"viewer"}}],"stop":"tool_use","cost":4,"credits":{"weekly":50,"weeklyLeft":46,"bonus":0,"resetsAt":"2026-12-07T15:00:00Z","bonusExpiresAt":null}}"#)
        }
        let request = ChatAssistRequest(locale: "ko", catalog: "mode: comics", values: "reader.rtl=off", messages: [
            .init(role: "user", text: "a"),
            .init(role: "assistant", text: "b", tools: [.changing([.init(id: "reader.rtl", value: "on")]), .opening("viewer")]),
            .init(role: "user", text: "c", results: ["reader.rtl: changed from off to on", "a button that opens viewer is shown"]),
        ])
        let answer = try await store.assist(request)
        let http = try XCTUnwrap(seen)
        XCTAssertEqual(http.url?.path, "/v1/assist")
        XCTAssertEqual(http.httpMethod, "POST")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(http.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["locale", "catalog", "values", "messages"], "data only: no prompt, model or tool definitions")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let tools = try XCTUnwrap(messages[1]["tools"] as? [[String: Any]])
        XCTAssertEqual(tools[0]["name"] as? String, "change_settings")
        XCTAssertEqual(((tools[0]["input"] as? [String: Any])?["changes"] as? [[String: String]])?.first, ["id": "reader.rtl", "value": "on"])
        XCTAssertEqual((tools[1]["input"] as? [String: String]), ["page": "viewer"])
        XCTAssertEqual(messages[2]["results"] as? [String], ["reader.rtl: changed from off to on", "a button that opens viewer is shown"])

        XCTAssertEqual(answer.text, "Done.")
        XCTAssertEqual(answer.tools, [.changing([.init(id: "reader.rtl", value: "on")]), .opening("viewer")], "a tool this build does not know is left out")
        XCTAssertEqual(answer.cost, 4)
        XCTAssertFalse(answer.refused)
        XCTAssertEqual(store.credits?.left, 46, "the credits left follow the answer")
    }

    func testTheStoreRegistersAgainForAStaleTokenAndReadsTheListWhenCreditsRunOut() async throws {
        let (store, transport) = store()
        var paths: [String] = []
        var assists = 0
        transport.respond = { request in
            let path = request.url?.path ?? ""
            paths.append(path)
            switch path {
            case "/v1/redeem": return (200, #"{"token":"fresh","unlocked":false,"credits":{"weekly":50,"weeklyLeft":1,"bonus":0}}"#)
            case "/v1/assist":
                assists += 1
                if assists == 1 { return (401, #"{"error":"token"}"#) }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh")
                return (429, #"{"error":"credits"}"#)
            default: return (404, #"{"error":"not_found"}"#)
            }
        }
        let request = ChatAssistRequest(locale: "en", catalog: "mode: comics", values: "", messages: [.init(role: "user", text: "hi")])
        do { _ = try await store.assist(request); XCTFail("no credits left") } catch { XCTAssertEqual(error as? ChatError, .credits) }
        XCTAssertEqual(Array(paths.prefix(3)), ["/v1/assist", "/v1/redeem", "/v1/assist"], "a stale token registers once and asks again")
        XCTAssertTrue(paths.dropFirst(3).contains("/v1/bots"), "out of credits reads the list again, for the reset time: \(paths)")
        XCTAssertEqual(store.credits?.left, 1)

        let (offline, quiet) = self.store()
        quiet.respond = { _ in throw URLError(.notConnectedToInternet) }
        do { _ = try await offline.assist(request); XCTFail("offline") } catch { XCTAssertEqual(error as? ChatError, .offline) }
        quiet.respond = { _ in (404, #"{"error":"off"}"#) }
        do { _ = try await offline.assist(request); XCTFail("off") } catch { XCTAssertEqual(error as? ChatError, .off) }
    }
}

/// The on-device engine beside Claude: the automatic fallback, Use On-Device AI Only, and what the answer says. The engine
/// is a stub: no model runs here.
@MainActor final class SettingsAssistantOnDeviceTests: XCTestCase {
    private var language = ""
    override func setUp() { super.setUp(); language = L10n.appLanguage; L10n.appLanguage = "en" }
    override func tearDown() { L10n.appLanguage = language; super.tearDown() }

    private func environment() throws -> AppEnvironment {
        let name = "settings-assistant-device-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return AppEnvironment(database: try .inMemory(), browserPreferences: defaults)
    }

    /// An engine that turns right to left on, and counts what it was asked.
    @MainActor private final class Engine {
        var available = true
        var asked: [(request: String, history: Int)] = []
        var failure: Error?
        var engine: SettingsAssistant.OnDeviceEngine {
            .init(name: "Apple Intelligence", isAvailable: { [unowned self] in available }) { [unowned self] request, items, _, history in
                asked.append((request, history.count))
                XCTAssertTrue(items.contains { $0.id == "reader.rtl" })
                if let failure { throw failure }
                return SettingsAssistant.Plan(changes: [("reader.rtl", "on")], reply: "ignored").answer
            }
        }
    }

    func testEveryKindOfClaudeFailureFallsBackOnDeviceAndSaysWhy() async throws {
        let failures: [(ChatError, String)] = [
            (.offline, "assistant.reason.offline"), (.credits, "assistant.reason.credits"), (.budget, "assistant.reason.budget"),
            (.closed, "assistant.reason.off"), (.off, "assistant.reason.off"), (.upstream, "assistant.reason.server"),
            (.server(500), "assistant.reason.server"), (.token, "assistant.reason.signIn"), (.rate, "assistant.reason.busy"),
            (.request, "assistant.reason.server"),
        ]
        for (failure, reason) in failures {
            let env = try environment()
            ReaderPreferences.defaults.removeObject(forKey: "reader.rtl")
            defer { ReaderPreferences.defaults.removeObject(forKey: "reader.rtl") }
            let engine = Engine()
            var sent = 0
            let assistant = SettingsAssistant(send: { _ in sent += 1; throw failure }, onDevice: engine.engine)
            assistant.onDeviceOnly = { false }
            await assistant.ask("read right to left", env: env, booru: false)
            let turn = try XCTUnwrap(assistant.turns.last)
            XCTAssertEqual(sent, 1, "Claude is asked first")
            XCTAssertEqual(engine.asked.count, 1, "\(failure)")
            XCTAssertFalse(turn.failed, "\(failure)")
            XCTAssertEqual(turn.changes.map(\.itemID), ["reader.rtl"], "\(failure)")
            XCTAssertEqual(ReaderPreferences.defaults.bool(forKey: "reader.rtl"), true)
            XCTAssertEqual(turn.reply, L10n.text("Changed %@.", L10n.text("Read Right to Left")), "the reply names the change exactly")
            XCTAssertEqual(turn.onDevice, "Apple Intelligence")
            XCTAssertEqual(SettingsAssistant.caption(turn), L10n.text("assistant.onDevice.fallback", "Apple Intelligence", L10n.text(reason)), "\(failure)")
            XCTAssertTrue(turn.answered, "an on-device answer goes back as history like Claude's")
        }
    }

    func testARefusalIsNotAFailureAndClaudesAnswerHasNoCaption() async throws {
        let env = try environment()
        let engine = Engine()
        var answers: [ChatAssistAnswer] = [.init(text: "", stop: "refusal", cost: 0), .init(text: "It's on the Viewer page.", tools: [.opening("viewer")])]
        let assistant = SettingsAssistant(send: { _ in answers.removeFirst() }, onDevice: engine.engine)
        assistant.onDeviceOnly = { false }
        await assistant.ask("something odd", env: env, booru: false)
        XCTAssertEqual(assistant.turns.last?.reply, L10n.text("assistant.error.refused"))
        await assistant.ask("where is reading direction?", env: env, booru: false)
        XCTAssertTrue(engine.asked.isEmpty, "Claude answered both: the on-device engine is not asked")
        XCTAssertNil(SettingsAssistant.caption(try XCTUnwrap(assistant.turns.last)))
    }

    func testOnDeviceOnlyNeverCallsTheServer() async throws {
        let env = try environment()
        defer { ReaderPreferences.defaults.removeObject(forKey: "reader.rtl") }
        let engine = Engine()
        var sent = 0
        let assistant = SettingsAssistant(send: { _ in sent += 1; return .init(text: "no") }, onDevice: engine.engine)
        assistant.onDeviceOnly = { true }
        await assistant.ask("read right to left", env: env, booru: false)
        await assistant.ask("and again", env: env, booru: false)
        XCTAssertEqual(sent, 0)
        XCTAssertEqual(engine.asked.map(\.history), [0, 1], "earlier on-device answers go to the next request")
        XCTAssertEqual(SettingsAssistant.caption(try XCTUnwrap(assistant.turns.first)), L10n.text("assistant.onDevice.answered", "Apple Intelligence"))

        engine.available = false
        await assistant.ask("one more", env: env, booru: false)
        XCTAssertEqual(sent, 0, "still never the server, even when the device cannot answer")
        XCTAssertEqual(assistant.turns.last?.reply, L10n.text("assistant.onDevice.unavailable"))
        XCTAssertTrue(assistant.turns.last?.failed == true)

        engine.available = true
        engine.failure = CancellationError()
        await assistant.ask("fails", env: env, booru: false)
        XCTAssertEqual(assistant.turns.last?.reply, L10n.text("assistant.onDevice.unavailable"))
        XCTAssertEqual(sent, 0)
    }

    func testWithoutAnOnDeviceModelTheErrorStaysAndTheSwitchIsHidden() async throws {
        let env = try environment()
        let engine = Engine()
        engine.available = false
        let assistant = SettingsAssistant(send: { _ in throw ChatError.offline }, onDevice: engine.engine)
        assistant.onDeviceOnly = { false }
        XCTAssertNil(assistant.availableOnDevice, "ⓘ shows Use On-Device AI Only only where the model can answer")
        await assistant.ask("read right to left", env: env, booru: false)
        XCTAssertEqual(assistant.turns.last?.reply, L10n.text("chat.error.offline"))
        XCTAssertTrue(engine.asked.isEmpty)
        engine.available = true
        XCTAssertEqual(assistant.availableOnDevice?.name, "Apple Intelligence")
        XCTAssertNil(SettingsAssistant(onDevice: nil).availableOnDevice)

        // Both fail: Claude's own error, as without the on-device model.
        engine.failure = CancellationError()
        let both = SettingsAssistant(send: { _ in throw ChatError.credits }, onDevice: engine.engine)
        both.onDeviceOnly = { false }
        await both.ask("read right to left", env: env, booru: false)
        XCTAssertTrue(both.turns.last?.outOfCredits == true)
        XCTAssertNil(both.turns.last?.onDevice)
    }

    func testTheSwitchIsStoredOnThisDeviceOnlyAndOffByDefault() {
        let saved = UserDefaults.standard.object(forKey: SettingsAssistant.onDeviceOnlyKey)
        defer { UserDefaults.standard.set(saved, forKey: SettingsAssistant.onDeviceOnlyKey) }
        UserDefaults.standard.removeObject(forKey: SettingsAssistant.onDeviceOnlyKey)
        XCTAssertFalse(SettingsAssistant.onDeviceOnlySetting)
        SettingsAssistant.onDeviceOnlySetting = true
        XCTAssertTrue(SettingsAssistant(onDevice: nil).onDeviceOnly())
        XCTAssertFalse(LibrarySyncAdapter.commonPreferences.contains(SettingsAssistant.onDeviceOnlyKey), "never synced (automatic backups keep it, as every device setting)")
    }

    func testThePlanBecomesClaudesToolsAndKeepsTheRequestsTags() {
        let changing = SettingsAssistant.Plan(changes: [("reader.rtl", "on")], reply: "words", open: "viewer").answer
        XCTAssertEqual(changing.tools, [.changing([.init(id: "reader.rtl", value: "on")])], "a page only when nothing changes")
        XCTAssertEqual(changing.text, "")
        XCTAssertEqual(changing.cost, 0)
        let opening = SettingsAssistant.Plan(reply: "It is on the Viewer page.", open: "viewer").answer
        XCTAssertEqual(opening.tools, [.opening("viewer")])
        XCTAssertEqual(opening.text, "It is on the Viewer page.")

        let items = SettingsCatalog.items(booru: false)
        XCTAssertEqual(SettingsAssistant.requestTags("Hide “artist:some_one” and big_breasts, please."), ["artist:some_one", "big_breasts"])
        let masked = SettingsAssistant.maskingTags("Hide male:males_only and big_breasts, then show male:males_only")
        XCTAssertEqual(masked.request, "Hide TAG1 and TAG2, then show TAG1")
        let plan = SettingsAssistant.unmaskingTags(masked.tags, in: .init(changes: [("search.hideTags", "TAG2"), ("reader.rtl", "on")], reply: "Hid TAG2."), items: items)
        XCTAssertEqual(plan.reply, "Hid big_breasts.")
        XCTAssertEqual(plan.changes.map(\.value), ["big_breasts", "on"])
    }

    func testTheSmallModelsListHasOnlyChangeableSettingsWithoutTheTags() throws {
        let env = try environment()
        env.defaultExcludedTags = "secret:one secret:two"
        let text = SettingsAssistant.onDeviceCatalog(SettingsCatalog.items(booru: false), env: env)
        XCTAssertTrue(text.split(separator: "\n").contains { $0.hasPrefix("search.hideTags |") && $0.hasSuffix("now: 2 tags") })
        XCTAssertFalse(text.contains("secret:"))
        XCTAssertFalse(text.contains("browse.recent |"))
    }
}
