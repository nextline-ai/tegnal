import SwiftUI
import Translation

struct LanguageSettingsSection: View {
    var booru = false
    /// Video mode's page: its own translation language and title switch, apart from image mode's.
    var video = false
    @Environment(AppEnvironment.self) private var env
    @SwiftUI.AppStorage(ArtistBrowsing.preferenceKey, store: ReaderPreferences.defaults) private var artistLanguage = "all"
    @SwiftUI.AppStorage(TagBrowsing.preferenceKey, store: ReaderPreferences.defaults) private var tagLanguage = "all"
    @SwiftUI.AppStorage(PreferredWorkLanguage.key, store: ReaderPreferences.defaults) private var preferredLanguage = "system"
    var body: some View {
        @Bindable var env = env
        Section(L10n.text("Language")) {
            Picker(L10n.text("App Language"), selection: $env.appLanguage) {
                Text(L10n.text("System Language")).tag("system")
                Text("English").tag("en")
                Text("한국어").tag("ko")
                Text("日本語").tag("ja")
            }.accessibilityIdentifier("settings.appLanguage")
            if !booru {
                HStack {
                    SettingsHelpLabel("Preferred Language", help: Self.preferredHelp)
                    Spacer()
                    Picker(L10n.text("Preferred Language"), selection: $preferredLanguage) {
                        Text(L10n.text("System Language")).tag("system")
                        Text(L10n.text("Korean")).tag("korean")
                        Text(L10n.text("Japanese")).tag("japanese")
                        Text(L10n.text("English")).tag("english")
                    }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier("settings.preferredLanguage")
                }
                languagePicker("Artist Works Language", help: Self.artistHelp, selection: $artistLanguage, identifier: "settings.artistLanguage")
                languagePicker("Tag Works Language", help: Self.tagHelp, selection: $tagLanguage, identifier: "settings.tagLanguage")
            }
            // Video mode translates only its list titles, so its translation language stays here; the viewers'
            // is in the Translation section below.
            if video {
                NavigationLink { TranslationLanguageSettings(booru: booru, video: video) } label: {
                    Label(L10n.text("Translation Language"), systemImage: "character.bubble")
                }.accessibilityIdentifier("settings.translationLanguage")
            }
        }
        if !video {
            CloudTranslationSwitchSection(booru: booru)
            ReaderTranslationSettingsSection(booru: booru)
        }
        // Comics and video lists can show their titles translated; image mode's posts have none.
        if !booru || video {
            FeedTitleTranslationSettings(video: video)
        }
    }

    static let preferredHelp = "When a work also comes in this language, work information and the viewer offer that version."
    static let artistHelp = "The language works start in when you open an artist, such as from a work's artist or a search for one artist. Changing the language there also changes this setting."
    static let tagHelp = "The language works start in when you open a single tag, such as from a work's tags. Changing the language there also changes this setting. Searches with several words keep All."

    private func languagePicker(_ title: String, help: String, selection: Binding<String>, identifier: String) -> some View {
        HStack {
            SettingsHelpLabel(title, help: help)
            Spacer()
            Picker(L10n.text(title), selection: selection) {
                Text(L10n.text("All")).tag("all")
                Text(L10n.text("Korean")).tag("korean")
                Text(L10n.text("Japanese")).tag("japanese")
                Text(L10n.text("English")).tag("english")
            }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier(identifier)
        }
    }
}

/// AI translation at the top of Language & Translation (2026-12-06 (e)): the tier's limited-time benefit card, Claude
/// AI Translation (on by default: pages go through TEGNAL's translation server and Claude; off, nothing goes there and the
/// device translates, an own API key still working from this device), the pages left, tiers, the community, and one
/// field for event and tier codes. Pages are never sold; longer explanations sit behind (i).
struct CloudTranslationSwitchSection: View {
    var booru = false
    @Environment(AppEnvironment.self) private var env
    @SwiftUI.AppStorage(CloudTranslationSwitch.key, store: ReaderPreferences.defaults) private var enabled = true
    @State private var translator = CloudTranslator.shared
    @Environment(\.openURL) private var openURL

    private var serverPages: Bool { enabled && !CloudTranslationKey.isSet }

    var body: some View {
        if serverPages, let status = translator.status, let pages = status.pages,
           let rung = status.ranks.first(where: { $0.rank == status.rank && $0.kind != .base && $0.kind != .review }) {
            Section {
                // Tapping the card opens the tiers; the hidden link keeps the list's chevron off the card.
                ZStack {
                    NavigationLink { CloudTranslationRanksView(status: status) } label: { EmptyView() }.opacity(0)
                    CloudTranslationBenefitCard(rung: rung, pages: pages, base: status.ranks.first { $0.kind == .base })
                }
                .accessibilityIdentifier("settings.cloudTranslation.benefit")
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        Section {
            Toggle(isOn: $enabled) {
                SettingsHelpLabel("Claude AI Translation",
                                  help: L10n.text("cloudTranslation.switch.footer") + (booru ? "" : " " + L10n.text("cloudTranslation.switch.footer.explore")),
                                  symbol: "sparkles")
            }.accessibilityIdentifier("settings.cloudTranslationSwitch")
            NavigationLink { CloudTranslationSettingsView() } label: {
                LabeledContent {
                    Text(CloudTranslationSettingsView.summary(translator))
                } label: {
                    Label(L10n.text("cloudTranslation.pagesRow"), systemImage: "doc.text.magnifyingglass")
                }
            }.accessibilityIdentifier("reader.settings.cloudTranslation")
            if serverPages, let status = translator.status, status.ranks.count > 1 {
                NavigationLink { CloudTranslationRanksView(status: status) } label: {
                    Label(L10n.text("cloudTranslation.ranks"), systemImage: "rosette")
                }.accessibilityIdentifier("settings.cloudTranslation.ranks")
            }
            if enabled {
                Button { openURL(CloudTranslationRanksView.discord) } label: {
                    Label(L10n.text("cloudTranslation.community"), systemImage: "person.2")
                }.accessibilityIdentifier("settings.cloudTranslation.community")
            }
        } header: {
            Text(L10n.text("AI Translation"))
        } footer: {
            if enabled { Text(L10n.text("cloudTranslation.notForSale")) }
        }
        // The pages come from the server, asked only while Claude AI Translation is on.
        .task(id: enabled) { await translator.refresh() }
        if enabled {
            ChatCodeField(chat: env.chat, hint: L10n.text("cloudTranslation.code.hint")) {}
                .onChange(of: env.chat.redeemed) { _, done in
                    if done != nil { Task { await translator.refresh() } }
                }
        }
    }
}

/// The viewers' translation options, kept per mode (comics in `ReaderPreferences.defaults`, image mode in
/// `booruDefaults`). They used to be in the viewer's settings, which now opens this page.
struct ReaderTranslationSettingsSection: View {
    var booru = false
    @SwiftUI.AppStorage(ReaderPreferences.continuousTranslationKey, store: ReaderPreferences.defaults) private var continuousTranslation = true
    @SwiftUI.AppStorage(ReaderTranslationStyle.backgroundKey, store: ReaderPreferences.defaults) private var translationBackground = ReaderTranslationStyle.Background.white.rawValue
    @SwiftUI.AppStorage(ReaderTranslationStyle.opacityKey, store: ReaderPreferences.defaults) private var translationOpacity = 1.0
    @SwiftUI.AppStorage(ReaderTranslationStyle.effectsKey, store: ReaderPreferences.defaults) private var keepsEffects = true
    @SwiftUI.AppStorage("reader.translationLanguage", store: ReaderPreferences.defaults) private var translationLanguage = "system"
    @State private var comicTextModels = ComicTextModelStore.shared

    init(booru: Bool = false) {
        self.booru = booru
        let preferences = booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults
        _translationBackground = SwiftUI.AppStorage(wrappedValue: ReaderTranslationStyle.Background.white.rawValue, ReaderTranslationStyle.backgroundKey, store: preferences)
        _translationOpacity = SwiftUI.AppStorage(wrappedValue: 1.0, ReaderTranslationStyle.opacityKey, store: preferences)
        _keepsEffects = SwiftUI.AppStorage(wrappedValue: true, ReaderTranslationStyle.effectsKey, store: preferences)
        _translationLanguage = SwiftUI.AppStorage(wrappedValue: "system", "reader.translationLanguage", store: preferences)
    }

    /// AI translation's own options apply: always in image mode, and in comics when it is the chosen method.
    private var usesAITranslation: Bool { ReaderTranslationSession.isSupported && (booru || continuousTranslation) }

    var body: some View {
        Section(L10n.text("Translation")) {
            if !booru && ReaderTranslationSession.isSupported {
                HStack {
                    SettingsHelpLabel("Translation Method", help: "translation.method.help")
                    Spacer()
                    Picker(L10n.text("Translation Method"), selection: $continuousTranslation) {
                        Text(L10n.text("AI Translation")).tag(true)
                        Text(L10n.text("Standard Translation")).tag(false)
                    }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier("reader.settings.continuousTranslation")
                }
            }
            NavigationLink { TranslationLanguageSettings(booru: booru) } label: {
                HStack {
                    Label(L10n.text("Translation Language"), systemImage: "character.bubble")
                    Spacer()
                    Text(translationLanguage == "system" ? L10n.text("System Language") : ReaderTranslationLanguage.name(translationLanguage))
                        .foregroundStyle(.secondary)
                }
            }.accessibilityIdentifier("settings.translationLanguage")
            NavigationLink { ComicTextSettingsView() } label: {
                HStack {
                    Text(L10n.text("Comic Text Recognition"))
                    Spacer()
                    Text(ComicTextSettingsView.status(installed: comicTextModels.installed != nil))
                        .foregroundStyle(.secondary)
                }
            }.accessibilityIdentifier("reader.settings.comicText")
            if usesAITranslation {
                Toggle(isOn: $keepsEffects) {
                    SettingsHelpLabel("Leave Sound Effects Untranslated", help: "Sound effects and any line of one to three letters, even in a speech balloon, stay as drawn. Hand-drawn effects are often misread, and translating them shows words that aren’t there.")
                }.accessibilityIdentifier("reader.settings.translationEffects")
                HStack {
                    SettingsHelpLabel("Text Background", help: "The color behind AI translation’s text. The text turns white on black and black on the others.")
                    Spacer()
                    Picker(L10n.text("Text Background"), selection: $translationBackground) {
                        ForEach(ReaderTranslationStyle.Background.allCases) { Text($0.title).tag($0.rawValue) }
                    }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier("reader.settings.translationBackground")
                }
                VStack(alignment: .leading) {
                    HStack {
                        Text(L10n.text("Background Opacity"))
                        Spacer()
                        Text(Int((translationOpacity * 100).rounded()).formatted(.percent)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $translationOpacity, in: ReaderTranslationStyle.opacityRange, step: 0.05)
                        .accessibilityLabel(L10n.text("Background Opacity"))
                        .accessibilityIdentifier("reader.settings.translationOpacity")
                }
            }
        }
    }
}

enum ReaderTranslationLanguage {
    static func preference(booru: Bool) -> String {
        (booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults).string(forKey: "reader.translationLanguage") ?? "system"
    }
    static func resolved(_ value: String) -> String { value == "system" ? L10n.systemLanguage : value }
    static func name(_ identifier: String) -> String {
        Locale(identifier: L10n.language).localizedString(forIdentifier: identifier) ?? identifier
    }
}

struct TranslationLanguageSettings: View {
    @SwiftUI.AppStorage private var language: String
    @State private var languages: [String] = []
    init(booru: Bool, video: Bool = false) {
        _language = video
            ? SwiftUI.AppStorage(wrappedValue: "system", FeedTitleTranslation.languageKey(video: true), store: FeedTitleTranslation.store(video: true))
            : SwiftUI.AppStorage(wrappedValue: "system", "reader.translationLanguage", store: booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults)
    }
    var body: some View {
        List {
            Section {
                HStack {
                    option("system", title: L10n.text("System Language"))
                    SettingsInfoButton(title: "Translation Language", message: "Uses your device’s language unless you choose another language below. Each mode remembers its own choice.")
                }
            }
            if #available(iOS 18.0, *) {
                Section(L10n.text("Choose a Language")) {
                    ForEach(languages, id: \.self) { option($0, title: ReaderTranslationLanguage.name($0)) }
                }
            }
        }
        .navigationTitle(L10n.text("Translation Language")).navigationBarTitleDisplayMode(.inline)
        .task {
            if #available(iOS 18.0, *) {
                languages = await LanguageAvailability().supportedLanguages.map(\.minimalIdentifier)
                    .sorted { ReaderTranslationLanguage.name($0).localizedStandardCompare(ReaderTranslationLanguage.name($1)) == .orderedAscending }
            }
        }
    }
    private func option(_ value: String, title: String) -> some View {
        Button { language = value } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if language == value { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }.contentShape(Rectangle())
        }.accessibilityIdentifier("translation.language." + value).accessibilityAddTraits(language == value ? [.isSelected] : [])
    }
}

/// The language whose version of a work is offered, in work information and the viewer.
enum PreferredWorkLanguage {
    static let key = "content.preferredLanguage"
    /// A work language: the chosen one, or the system's when it is one works come in, else English.
    static var resolved: String {
        let chosen = ReaderPreferences.defaults.string(forKey: key) ?? "system"
        if chosen != "system" { return chosen }
        return systemLanguage(Locale.preferredLanguages.first ?? "en")
    }
    static func systemLanguage(_ identifier: String) -> String {
        switch Locale(identifier: identifier).language.languageCode?.identifier {
        case "ko": "korean"
        case "ja": "japanese"
        default: "english"
        }
    }
}
