import XCTest
@testable import TEGNAL

/// Settings' pages, search and the Apple Intelligence assistant's checks on what the model asks for.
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

    func testAssistantAppliesOnlyListedAllowedChangesAndUndoRestoresThem() throws {
        let (env, cleanUp) = try environment()
        defer { cleanUp() }
        env.gridColumns = 0
        env.defaultExcludedTags = "tag:a"
        let items = SettingsCatalog.items(booru: false).filter { $0.control != nil }
        let plan = SettingsAssistant.Plan(changes: [
            ("appearance.thumbnailSize", "5"),
            ("appearance.thumbnailSize", "2"),
            ("search.hideTags", "male:males_only tag:a"),
            ("unknown.setting", "on"),
            ("reader.mode", "sideways"),
            ("appearance.noSpacing", env.removesGridPadding ? "on" : "off"),
        ], reply: "Done", open: "viewer")
        let result = SettingsAssistant.apply(plan, items: items, env: env)
        XCTAssertEqual(env.gridColumns, 2, "a setting named twice keeps the last value")
        XCTAssertEqual(env.defaultExcludedTags, "tag:a male:males_only", "tags join the list once")
        XCTAssertEqual(result.changes.map(\.itemID), ["appearance.thumbnailSize", "search.hideTags"], "unknown ids, disallowed values and unchanged settings are skipped")
        XCTAssertEqual(result.changes.first?.previous, "0")
        XCTAssertNil(result.open, "a page is offered only when nothing could change")

        let remove = SettingsAssistant.apply(.init(changes: [("search.showHiddenTags", "tag:a")]), items: items, env: env)
        XCTAssertEqual(env.defaultExcludedTags, "male:males_only")
        XCTAssertEqual(remove.changes.count, 1)

        for change in (result.changes + remove.changes).reversed() { items.first { $0.id == change.itemID }?.control?.set(env, change.previous) }
        XCTAssertEqual(env.gridColumns, 0)
        XCTAssertEqual(env.defaultExcludedTags, "tag:a")

        let nothing = SettingsAssistant.apply(.init(changes: [], open: "privacy"), items: items, env: env)
        XCTAssertEqual(nothing.open, .privacy)
        XCTAssertNil(SettingsAssistant.apply(.init(open: "elsewhere"), items: items, env: env).open)
    }

    func testTagsKeepTheSpellingTheRequestWroteThemIn() {
        let items = SettingsCatalog.items(booru: false)
        XCTAssertEqual(SettingsAssistant.requestTags("male:males_only 태그가 붙은 작품은 숨겨 줘"), ["male:males_only"])
        XCTAssertEqual(SettingsAssistant.requestTags("Hide “artist:some_one” and big_breasts, please."), ["artist:some_one", "big_breasts"])
        XCTAssertEqual(SettingsAssistant.requestTags("Set it to 10:30 or : nothing"), ["10:30"])
        let masked = SettingsAssistant.maskingTags("Hide male:males_only and big_breasts, then show male:males_only")
        XCTAssertEqual(masked.request, "Hide TAG1 and TAG2, then show TAG1")
        XCTAssertEqual(masked.tags, ["male:males_only", "big_breasts"])
        let plan = SettingsAssistant.unmaskingTags(masked.tags, in: .init(changes: [("search.hideTags", "TAG2"), ("search.showHiddenTags", "male"), ("reader.rtl", "on")], reply: "Hid TAG2."), items: items)
        XCTAssertEqual(plan.reply, "Hid big_breasts.")
        XCTAssertEqual(plan.changes.map(\.value), ["big_breasts", "male:males_only big_breasts", "on"], "named tags come back; a value without one takes the request's tags; other settings pass through")
        let plain = SettingsAssistant.unmaskingTags([], in: .init(changes: [("search.hideTags", "spoilers")]), items: items)
        XCTAssertEqual(plain.changes.first?.value, "spoilers", "a request without written tags keeps the model's")
    }

    func testCatalogTellsTheModelEachSettingsValuesAndCurrentValue() throws {
        let (env, cleanUp) = try environment()
        defer { cleanUp() }
        env.appTheme = .light
        let text = SettingsAssistant.catalog(SettingsCatalog.items(booru: false), env: env)
        let theme = try XCTUnwrap(text.split(separator: "\n").first { $0.hasPrefix("appearance.theme |") })
        XCTAssertTrue(theme.contains("dark/light/system"))
        XCTAssertTrue(theme.hasSuffix("now: light"))
        env.defaultExcludedTags = "secret:one secret:two"
        let excluded = try XCTUnwrap(SettingsAssistant.catalog(SettingsCatalog.items(booru: false), env: env).split(separator: "\n").first { $0.hasPrefix("search.hideTags |") })
        XCTAssertTrue(excluded.hasSuffix("now: 2 tags"), "the user's own tags never reach the model")
        XCTAssertFalse(text.contains("browse.recent |"), "pages without a control are not offered to the model")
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

/// The real on-device model, where this Mac or device runs Apple Intelligence; skipped elsewhere.
@MainActor final class SettingsAssistantModelTests: XCTestCase {
    func testOnDeviceModelTurnsRequestsIntoAllowedChanges() async throws {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *), SettingsAssistant.isAvailable else { throw XCTSkip("Apple Intelligence is not available here") }
        let language = L10n.appLanguage
        defer { L10n.appLanguage = language }
        let name = "settings-model-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let env = AppEnvironment(database: try .inMemory(), browserPreferences: defaults)
        let items = SettingsCatalog.items(booru: false).filter { $0.control != nil }
        let cases: [(language: String, request: String, expected: [String: String])] = [
            ("en", "Make the grid 2 columns and use the light theme", ["appearance.thumbnailSize": "2", "appearance.theme": "light"]),
            ("ko", "웹툰처럼 세로로 쭉 스크롤해서 보고 싶어", ["reader.mode": "continuous"]),
            ("ko", "화면 꺼지지 않게 해 줘", ["reader.keepAwake": "on"]),
            ("ja", "右から左に読みたい", ["reader.rtl": "on"]),
            ("ko", "male:males_only 태그가 붙은 작품은 탐색에서 안 보이게 해 줘", ["search.hideTags": "male:males_only"]),
            ("en", "Dim the screen by 30 percent while reading", ["reader.dimming": "30"]),
            ("en", "What's the weather like today?", [:]),
            ("ko", "썸네일을 2열로 크게 보여 줘", ["appearance.thumbnailSize": "2"]),
        ]
        for test in cases {
            L10n.appLanguage = test.language
            let masked = SettingsAssistant.maskingTags(test.request)
            let plan = SettingsAssistant.unmaskingTags(masked.tags, in: try await SettingsModel.plan(request: masked.request, items: items, env: env, history: ""), items: items)
            print("[settings model]", test.request, "→", plan.changes, plan.reply, plan.open ?? "-")
            for (id, value) in test.expected {
                let item = try XCTUnwrap(items.first { $0.id == id })
                XCTAssertTrue(plan.changes.contains { $0.id == id && item.control?.normalized($0.value) == value }, "\(test.request) sets \(id) to \(value)")
            }
            if test.expected.isEmpty { XCTAssertTrue(plan.changes.isEmpty, "\(test.request) changes nothing") }
        }
        #else
        throw XCTSkip("FoundationModels is not in this SDK")
        #endif
    }
}
