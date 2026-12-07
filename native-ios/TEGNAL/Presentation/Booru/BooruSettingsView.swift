import SwiftUI
import CryptoKit

private struct ServerEdit: Identifiable {
    let id = UUID()
    var server: BooruServer?
}

struct BooruServersView: View {
    @Environment(BooruStore.self) private var store
    @State private var editing: ServerEdit?
    @State private var deleting: BooruServer?
    @State private var folderSettings: String?
    var body: some View {
        List {
            Section {
                ForEach(store.servers) { server in
                    HStack {
                        Button { store.perform { try store.toggleServer(server) } } label: {
                            HStack(spacing: 12) {
                                Image(systemName: store.selectedServerIDs.contains(server.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
                                // The name the app uses for the server everywhere, over its address.
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.displayName).foregroundStyle(.primary)
                                    if server.isLocalFolder { Label(L10n.text("Folder on This Device"), systemImage: "folder").font(.footnote).foregroundStyle(.secondary) }
                                    else { Text(server.baseURL.host ?? server.baseURL.absoluteString).font(.footnote).foregroundStyle(.secondary) }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                            // Safe Mode browses Safebooru alone; the other servers stay, unchosen, until it is off.
                            .disabled(store.safeMode && !server.isSafebooru)
                        Button {
                            if server.isLocalFolder { folderSettings = LocalFolders.folder(server: server)?.id } else { editing = .init(server: server) }
                        } label: { Image(systemName: "slider.horizontal.3") }
                            .buttonStyle(.borderless).accessibilityLabel(L10n.text("Edit") + " " + server.displayName)
                            .accessibilityIdentifier("booru.editServer.\(server.id)")
                    }.padding(.vertical, 4).swipeActions {
                        Button(L10n.text("Delete"), role: .destructive) { deleting = server }
                    }
                }
                Button(L10n.text("Add a Server"), systemImage: "plus") { editing = .init() }.accessibilityIdentifier("booru.addServer")
                ConnectFolderButton(kind: .images, identifier: "booru.addFolder")
            } header: { SettingsHelpLabel("Servers", help: "Add a supported image website, then select the servers you want to search. Each server keeps its own favorites and filters.") }
        }.navigationTitle(L10n.text("Servers")).settingsTitleMode()
            .navigationDestination(item: $folderSettings) { id in
                LocalFolderSettingsView(folderID: id) {
                    guard let server = store.servers.first(where: { LocalFolders.folder(server: $0)?.id == id }) else { return }
                    store.perform { try store.deleteServer(server) }
                }
            }
            .appSheet(item: $editing) { item in WebsiteConnectionEditor(server: item.server) }
            .confirmationDialog(L10n.text("Delete Server?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button(L10n.text("Delete"), role: .destructive) {
                    if let deleting {
                        store.perform {
                            try store.deleteServer(deleting)
                            BooruAccounts.shared.setIdentity(nil, serverID: deleting.id)
                            BooruAccounts.shared.favorites.remove(deleting.id, declined: false)
                            Task { await BooruBrowserSession.reset(deleting) }
                        }
                    }
                    deleting = nil
                }
            } message: { Text(L10n.text("This removes the server and its Booru favorites, saved tags, artists, history and blacklist from this device.")) }
    }
}

enum ServerType: Hashable, Identifiable, Sendable {
    case comics
    case booru(BooruEngine)
    case video(VideoEngine)

    var id: String {
        switch self {
        case .comics: return "comics"
        case .booru(let engine): return engine.rawValue
        case .video(let engine): return "video." + engine.rawValue
        }
    }

    var title: String {
        switch self {
        case .comics: return L10n.text("Comics Mode")
        case .booru(let engine): return engine.title
        case .video: return L10n.text("Video Mode")
        }
    }

    var icon: String {
        switch self {
        case .comics: return AppMode.manga.icon
        case .booru: return "checkmark.circle"
        case .video: return AppMode.video.icon
        }
    }

    var mode: AppMode {
        switch self {
        case .comics: return .manga
        case .booru: return .booru
        case .video: return .video
        }
    }

    /// The kind of website a home page belongs to, by what the page is made of: a comics site, one
    /// of the image engines, or a video site. Nil when it is none the app knows. Nothing is assumed:
    /// a page that shows first visitors a check or a sign-in is not recognized, and its mode is then
    /// chosen by hand.
    static func recognizing(_ html: String) -> Self? {
        if comicsKind(in: html) != nil { return .comics }
        if let engine = BooruEngine.recognizing(html) { return .booru(engine) }
        if let engine = VideoEngine.recognizing(html) { return .video(engine) }
        return nil
    }

    /// Which kind of comics website a page belongs to, by what it is made of.
    static func comicsKind(in html: String) -> MangaUrls.Backend? {
        if MangaUrls.isDocumentPage(html) { return .document }
        if MangaUrls.isIndexedPage(html) { return .indexed }
        if MangaUrls.isKeyedPage(html) { return .keyed }
        if MangaUrls.isPagedPage(html) { return .paged }
        return nil
    }

    /// A website known beforehand, by the digest of its domain: these greet a first visitor with a
    /// check or a sign-in page, which says nothing about what is behind it. Digests, never names.
    static func known(host: String?) -> Self? {
        let labels = BooruServer.bareHost(host ?? "").split(separator: ".")
        guard labels.count >= 2 else { return nil }
        let digest = SHA256.hash(data: Data(labels.suffix(2).joined(separator: ".").utf8)).map { String(format: "%02x", $0) }.joined()
        if knownComics[digest] != nil { return .comics }
        if let engine = knownVideo[digest] { return .video(engine) }
        return nil
    }
    private static let knownComics: [String: MangaUrls.Backend] = [
        "18a79419bbf79acdbb5373ec92b740e97544190c818551fabb8cb8cbfa089be4": .indexed,
        "1b047e60dd887a4f010dc3ee0c3305b011d3ee6e40b8cd8d7a70c5fe74efc955": .keyed,
        "3eb2fe8d6f00dba0f737d0c6996400f0b2bd7b989f0d2922dadaaca1f3dddfe6": .keyed,
        "6d28064055636bffaf59e71045943debcd9daf018ac4d7a2b6479433d75af76a": .document,
        "f7421b694fd09a397504ec051a72405a9c582df17678d2371165d7c28ae3da82": .document,
        "9dddff112b8c038f94946205a1cafe99d0820e88192028ad751405fc107f8544": .paged,
    ]

    /// The kind of a comics website known beforehand, by the digest of its domain.
    static func knownComicsKind(host: String?) -> MangaUrls.Backend? {
        let labels = BooruServer.bareHost(host ?? "").split(separator: ".")
        guard labels.count >= 2 else { return nil }
        let digest = SHA256.hash(data: Data(labels.suffix(2).joined(separator: ".").utf8)).map { String(format: "%02x", $0) }.joined()
        return knownComics[digest]
    }
    private static let knownVideo: [String: VideoEngine] = [
        "f451a0ce975dbd22a62bd8204a25038ba485ac621a6f2fe2c605d7f3025c7a29": .tube,
        "fa5a46404fb6405a5107dd41215b6531cbf0c156c3c8d09aef8460453d5101b9": .scripted,
        "91d6c40c6b45af31b73ab898e989b57d98885fd160622ef8c6ac07ecf05f933a": .scripted,
        "240da92e5f738b73a4bc617e1617e5b380b804d65ba0ba4772c9bf232a337166": .scripted,
        "cef4047af2dc900f3108b9981dd383b62c885bf18d29d7a9c173b7509a81595b": .scripted,
        "6eba6edf984bf767ab88553aed11872a8842cc576daee425e12fb16f6722ad06": .hydrated,
        "7150cb10cf043d85e7381b17d0bbac237aba804d792abd76c30229f7db0d4fb6": .hydrated,
        "ded954c9461dc3b29a570fca219187973b68f1a76d4f15dc4d6fa4eb7e88cab0": .hydrated,
        "4b828231e17ec514c2bda3ff9bab6a9aa8702bd0c8e974f71708507a386676ed": .hydrated,
        "02a847654295a66c76a18a34fac66089cb8ea27306cae80cdd5b3210fa75674c": .hydrated,
        "b41d32862854b90ed90dd9c613c3e8e884812cf2d6ab43b615b06208a1f92897": .hydrated,
        "b2c11c3654848f5350f071678c9ede9142621e1010f633958a9e61b61e71c9f2": .hydrated,
        "09d5f175da2e8baf366b34e8c21bd010df7078af74b969c7af43894e10c75e89": .hydrated,
        "0b383673b7150e88626ce18ba619bfe35e93440d15e10cee343269f4ca9d0322": .hydrated,
        "e63dd75bbec48ccdeffd1d10da70e9c82e3c9ab5da374827beaeec4435ad1d42": .hydrated,
        "446d98a86986f9b1199580b7bf942e85b50ab2f3c2b686cbffbc6ff953409acd": .hydrated,
    ]

    /// A page that stands in front of the website: a browser check, or a sign-in form. The website's
    /// own pages may come once the check passes, or at another address.
    static func isGate(_ html: String) -> Bool {
        let checks = ["Just a moment", "challenge-platform", "cf-chl", "cf_chl", "Checking your browser", "captcha", "turnstile", "leastFactor"]
        if checks.contains(where: { html.range(of: $0, options: .caseInsensitive) != nil }) { return true }
        if html.range(of: #"<input[^>]+type=["']?password"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        // A page with next to nothing on it is a redirect or a shell still to be filled in.
        return html.count < 600
    }

    /// Addresses that show a website's own lists even when its front page is a gate, by kind of website.
    private static let probes: [(path: String, recognize: (String) -> ServerType?)] = [
        ("/video", { VideoEngine.recognizing($0).map(ServerType.video) }),
        ("/categories", { VideoEngine.recognizing($0).map(ServerType.video) }),
    ]

    /// Throws when the website could not be reached at all; returns nil when it answered with a page of no known kind.
    ///
    /// In order: a website known beforehand; what the front page is made of; and, when the front page
    /// is a gate, the same page again once the check has had time to pass, then a few addresses that
    /// list a website's content directly. Each step is one request, a few seconds apart.
    @MainActor static func detect(at url: URL, wait: Duration = .seconds(3), loadHTML: (URL) async throws -> String = { try await ContentBrowserTransport.inspectWebsite(at: $0) }) async throws -> Self? {
        try await detectKind(at: url, wait: wait, loadHTML: loadHTML)?.type
    }

    /// The website's mode and, for a comics website, its kind when the page shows it.
    @MainActor static func detectKind(at url: URL, wait: Duration = .seconds(3), loadHTML: (URL) async throws -> String = { try await ContentBrowserTransport.inspectWebsite(at: $0) }) async throws -> (type: Self, kind: MangaUrls.Backend?)? {
        if let engine = BooruEngine.suggested(for: url) { return (.booru(engine), nil) }
        if let known = known(host: url.host) { return (known, knownComicsKind(host: url.host)) }
        var load = loadHTML
        #if DEBUG
        if ContentUITestSupport.enabled { load = { try await ContentUITestSupport.websiteHTML(for: $0) } }
        #endif
        func found(_ html: String) -> (type: Self, kind: MangaUrls.Backend?)? { recognizing(html).map { ($0, comicsKind(in: html)) } }
        var html = try await load(url)
        if let type = found(html) { return type }
        guard isGate(html) else { return nil }
        // The in-app browser keeps what a passed check gave it, so the page behind the gate may now show.
        for _ in 0..<2 {
            try await Task.sleep(for: wait)
            guard let again = try? await load(url) else { break }
            html = again
            if let type = found(html) { return type }
            if !isGate(html) { return nil }
        }
        for probe in probes {
            guard let address = URL(string: probe.path, relativeTo: url)?.absoluteURL, let page = try? await load(address) else { continue }
            if let type = probe.recognize(page) { return (type, nil) }
            if let type = found(page) { return type }
            try await Task.sleep(for: wait)
        }
        return nil
    }
}

struct WebsiteModeGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            mode(.manga, description: "Read multi-page works by their work number.", icon: AppMode.manga.icon)
            mode(.booru, description: "Browse individual images using tags.", icon: "photo")
            mode(.video, description: "website.videoModeGuide", icon: AppMode.video.icon)
        }.accessibilityElement(children: .contain).accessibilityIdentifier("website.modeGuide")
    }
    private func mode(_ mode: AppMode, description: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(.tint).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(mode.title).font(.subheadline.bold())
                Text(L10n.text(description)).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct WebsiteConnectionEditor: View {
    let server: BooruServer?
    var initialAddress = ""
    @Environment(AppEnvironment.self) private var env
    @Environment(BooruStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    /// Where the server's images land when no folder is chosen.
    @State private var saveFolder = ""
    /// The mode and type picked by hand; nil follows what the address was recognized as.
    @State private var modeChoice: AppMode?
    @State private var serverTypeChoice: ServerType?
    /// A comics website's kind picked by hand; nil leaves it to the app to find out.
    @State private var kindChoice: MangaUrls.Backend?
    @State private var showOptions = false
    private enum Detection: Equatable {
        /// `unknown`: the website answered, with a page of no kind the app knows. `failed`: it could not be reached.
        case idle, checking(URL), recognized(URL, ServerType, MangaUrls.Backend?), unknown(URL), failed(URL)
    }
    @State private var detection = Detection.idle
    @State private var detectionRetry = 0
    private var needsConnectionHelp: Bool {
        if case .failed(let url) = detection { return url == addressURL }
        return false
    }
    private var isUnrecognized: Bool {
        if case .unknown(let url) = detection { return url == addressURL }
        return false
    }
    private var addressURL: URL? { try? BooruServer.validatedURL(address) }
    private var allowsComics: Bool { server == nil }

    private var detectedServerType: ServerType? {
        if case .recognized(let url, let type, _) = detection, url == addressURL { return type }
        if let suggested = addressURL.flatMap(BooruEngine.suggested) {
            return .booru(suggested)
        }
        return nil
    }

    private var detectedKind: MangaUrls.Backend? {
        if case .recognized(let url, _, let kind) = detection, url == addressURL { return kind }
        return nil
    }

    private var effectiveMode: AppMode? { modeChoice ?? detectedServerType?.mode }

    /// The type within the mode: picked, else recognized, else the mode's only one.
    private var effectiveServerType: ServerType? {
        switch effectiveMode {
        case .manga: return .comics
        case .booru:
            if case .booru = serverTypeChoice { return serverTypeChoice }
            if case .booru = detectedServerType { return detectedServerType }
            return nil
        case .video:
            if case .video = serverTypeChoice { return serverTypeChoice }
            if case .video = detectedServerType { return detectedServerType }
            return VideoEngine.allCases.count == 1 ? .video(VideoEngine.allCases[0]) : nil
        case nil: return nil
        }
    }

    private var modeSelection: Binding<AppMode?> {
        Binding(get: { effectiveMode }, set: { mode in
            guard mode != effectiveMode else { return }
            modeChoice = mode; serverTypeChoice = nil; kindChoice = nil
        })
    }

    private var typeSelection: Binding<ServerType?> {
        Binding(get: { effectiveServerType }, set: { serverTypeChoice = $0 })
    }

    private func modeTitle(_ mode: AppMode) -> String {
        switch mode {
        case .manga: return L10n.text("Comics")
        case .booru: return L10n.text("Images")
        case .video: return L10n.text("Videos")
        }
    }

    private var automaticKindTitle: String {
        guard let detectedKind else { return L10n.text("Automatic") }
        return L10n.text("Automatic") + " · " + detectedKind.title
    }

    private var isComics: Bool {
        effectiveServerType == .comics
    }

    @State private var account = ""
    @State private var apiKey = ""
    @State private var error: String?
    @State private var initialized = false
    @State private var validating = false
    var body: some View {
        NavigationStack { form }
    }

    private var form: some View {
        Form {
            Section {
                TextField("https://example.com", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .disabled(server != nil).accessibilityIdentifier("booru.serverURL")
                    .accessibilityLabel(L10n.text("Website Address"))
                // Every server has a name, used for it throughout the app.
                if case .booru = effectiveServerType {
                    LabeledContent(L10n.text("Name")) {
                        TextField(L10n.text("Name"), text: $name, prompt: Text(addressURL?.host ?? ""))
                            .multilineTextAlignment(.trailing).accessibilityIdentifier("booru.serverName")
                    }
                }
            } header: { SettingsHelpLabel("Website Address", help: "Enter the website’s home address. Automatic identifies the website and opens the matching Comics or Image mode.") }
            Section {
                // The mode and its type follow what the address was recognized as until one is picked.
                Picker(L10n.text("Mode"), selection: modeSelection) {
                    if effectiveMode == nil { Text(L10n.text("Select")).tag(nil as AppMode?) }
                    ForEach(allowsComics ? [AppMode.manga, .booru, .video] : [.booru]) { mode in
                        Text(modeTitle(mode)).tag(Optional(mode))
                    }
                }.accessibilityIdentifier("website.mode")
                switch effectiveMode {
                case .manga:
                    // Comics websites are told apart when connecting; Automatic names the kind already seen.
                    Picker(L10n.text("website.type"), selection: $kindChoice) {
                        Text(automaticKindTitle).tag(nil as MangaUrls.Backend?)
                        ForEach(MangaUrls.Backend.allCases, id: \.self) { kind in
                            Text(kind.title).tag(Optional(kind))
                        }
                    }.accessibilityIdentifier("website.type")
                case .booru:
                    Picker(L10n.text("website.type"), selection: typeSelection) {
                        if effectiveServerType == nil { Text(L10n.text("Select")).tag(nil as ServerType?) }
                        ForEach(BooruEngine.allCases) { engine in
                            Text(engine.shortTitle).tag(Optional(ServerType.booru(engine)))
                        }
                    }.accessibilityIdentifier("booru.serverEngine")
                case .video:
                    Picker(L10n.text("website.type"), selection: typeSelection) {
                        ForEach(VideoEngine.allCases) { engine in
                            Text(engine.shortTitle).tag(Optional(ServerType.video(engine)))
                        }
                    }.accessibilityIdentifier("website.type")
                case nil:
                    EmptyView()
                }
                if case .checking(let url) = detection, url == addressURL, modeChoice == nil {
                    ProgressView(L10n.text("Identifying website…")).accessibilityIdentifier("website.detecting")
                } else if modeChoice == nil, needsConnectionHelp {
                    // Not "unknown": the website never answered.
                    Label(L10n.text("website.blocked"), systemImage: "wifi.exclamationmark")
                        .font(.footnote).foregroundStyle(.orange).accessibilityIdentifier("website.blocked")
                } else if modeChoice == nil, isUnrecognized {
                    Label(L10n.text("website.unrecognized"), systemImage: "questionmark.circle")
                        .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("website.unrecognized")
                }
            } header: { Text(L10n.text("Connection")) }
            if needsConnectionHelp {
                Section {
                    Text(ContentError.initialConnectionHelp)
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("website.connectionHelp")
                    Button(L10n.text("Try Again")) { detectionRetry += 1 }
                        .accessibilityIdentifier("website.retryDetection")
                }
            }
            if case .booru(let engine) = effectiveServerType {
                Section {
                    DisclosureGroup(isExpanded: $showOptions) {
                        if engine != .oldGelbooru {
                            TextField(L10n.text(engine == .gelbooru ? "User ID" : "Username"), text: $account).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .onChange(of: account) { fillPastedAPIAccess() }
                            SecureField(L10n.text(engine == .moebooru ? "Password Hash" : "API Key"), text: $apiKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .onChange(of: apiKey) { fillPastedAPIAccess() }
                            if engine == .gelbooru {
                                Text(L10n.text("You can paste the whole “&api_key=…&user_id=…” line from your account options on the website into either field."))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    } label: {
                        SettingsHelpLabel("Additional Options", help: "Optional account details can improve access on some websites. Copy them from that website’s account settings; they are stored securely in Keychain.")
                            .accessibilityIdentifier("booru.serverOptions")
                    }
                }
            }
            if let server {
                BooruAccountSection(server: server)
                // The server's connection and filters, which image mode's settings no longer list.
                Section {
                    Picker(selection: $saveFolder) {
                        ForEach(store.folders(forServer: server.id)) { Text($0.displayName).tag($0.id) }
                    } label: { Label(L10n.text("Default Save Folder"), systemImage: "folder") }
                        .accessibilityIdentifier("booru.saveFolder")
                    NavigationLink { BooruBlacklistView(server: server) } label: { Label(L10n.text("Tag Blacklist"), systemImage: "eye.slash") }
                        .accessibilityIdentifier("booru.blacklist")
                    Button(L10n.text("Validate Client"), systemImage: "checkmark.shield") { validating = true }.accessibilityIdentifier("booru.validate")
                    NavigationLink { BooruCookiesView(server: server) } label: { Label(L10n.text("Cookies"), systemImage: "network.badge.shield.half.filled") }
                        .accessibilityIdentifier("booru.cookies")
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }.navigationTitle(L10n.text(server == nil ? "Connect a Website" : "Edit Server"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Save"), action: save)
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || effectiveServerType == nil)
                        .accessibilityIdentifier("booru.serverSave")
                }
            }
            .appSheet(isPresented: $validating) { if let server { BooruValidationView(server: server) } }
            .onAppear {
                guard !initialized else { return }; initialized = true
                guard let server else { address = initialAddress; return }
                name = server.displayName; address = server.baseURL.absoluteString
                modeChoice = .booru; serverTypeChoice = .booru(server.engine); showOptions = true
                saveFolder = (try? store.database.read { try BooruStore.defaultFolder(for: server.id, db: $0) }) ?? ""
                do { let credentials = try BooruKeychain.read(serverID: server.id); account = credentials.account; apiKey = credentials.apiKey }
                catch { self.error = error.localizedDescription }
            }
            .task(id: "\(addressURL?.absoluteString ?? "")|\(detectionRetry)") {
                detection = .idle
                if server == nil { modeChoice = nil; serverTypeChoice = nil; kindChoice = nil }
                guard allowsComics, server == nil, let url = addressURL,
                      BooruEngine.suggested(for: url) == nil else { return }
                detection = .checking(url)
                do {
                    try await Task.sleep(for: .milliseconds(400))
                    let found = try await ServerType.detectKind(at: url)
                    try Task.checkCancellation()
                    guard addressURL == url else { return }
                    detection = found.map { .recognized(url, $0.type, $0.kind) } ?? .unknown(url)
                } catch {
                    if !Task.isCancelled, addressURL == url { detection = .failed(url) }
                }
            }
    }
    /// Gelbooru's API access line, pasted into either field, fills both.
    private func fillPastedAPIAccess() {
        for text in [account, apiKey] {
            if let pasted = BooruCredentials.pastedAPIAccess(text) { account = pasted.account; apiKey = pasted.apiKey; return }
        }
    }

    private func save() {
        guard let effectiveServerType else { return }
        switch effectiveServerType {
        case .comics:
            // A kind picked by hand is the only one the app looks for on this website.
            ComicSites.setExpectedKind(kindChoice, forSite: AppEnvironment.normalizedComicsAddress(address))
            if env.verifySite(input: address) {
                dismiss()
                env.mode = .manga
            } else {
                self.error = L10n.text("This address is not supported. Check the website address and try again.")
            }
        case .video(let engine):
            guard let url = try? BooruServer.validatedURL(address), VideoStore.shared.connect(url, engine: engine) != nil else {
                self.error = L10n.text("This address is not supported. Check the website address and try again.")
                return
            }
            dismiss()
            env.mode = .video
        case .booru(let engine):
            do {
                let url = try BooruServer.validatedURL(address)
                let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                // Uncategorized is where a server saves unless told otherwise, so it is never stored as a choice.
                let chosenFolder = saveFolder.isEmpty || BooruFolder.isUncategorized(saveFolder) ? nil : saveFolder
                let value = BooruServer(id: server?.id ?? UUID().uuidString, name: displayName.isEmpty ? (url.host ?? url.absoluteString) : displayName, baseURL: url, engine: engine,
                                        saveFolder: server == nil ? nil : chosenFolder)
                guard !store.servers.contains(where: { $0.id != value.id && $0.baseURL == url }) else { throw BooruError.duplicateServer }
                let credentials = BooruCredentials(account: account, apiKey: apiKey).normalized
                guard credentials.account.isEmpty == credentials.apiKey.isEmpty else { throw BooruError.authentication }
                try BooruKeychain.save(credentials, serverID: value.id)
                try store.saveServer(value)
                if server == nil { try store.setSelectedServers(store.selectedServerIDs + [value.id]) }
                // Account details saved here sign the account in, as a sign-in on the website does.
                let accounts = env.booruAccounts
                if !credentials.isEmpty { Task { await accounts.discover(value, force: true) } }
                dismiss()
                env.mode = .booru
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct BooruBlacklistView: View {
    let server: BooruServer
    @Environment(BooruStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    var body: some View {
        Form {
            Section {
                TextEditor(text: $text).frame(minHeight: 240).font(.body)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("booru.blacklistText")
            } header: { SettingsHelpLabel("Tag Blacklist", help: "Enter one rule per line to hide matching images. You can use a tag, rating:explicit, id:123 or artist:name. Delete a rule to show those images again.") }
            Section(L10n.text("Example")) { Text("spoilers\ngore -scenery\nrating:explicit\nartist_*").font(.footnote).foregroundStyle(.secondary) }
            AddonAddedTermsSection(title: "Hidden by Add-ons", terms: AddonRuntime.shared.effects.imageExclude, mode: .images)
        }.navigationTitle(server.displayName).navigationBarTitleDisplayMode(.inline)
            .onAppear { text = store.blacklist(serverID: server.id) }
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button(L10n.text("Save")) {
                    do { try store.setBlacklist(text, serverID: server.id); dismiss() }
                    catch { store.error = error.localizedDescription }
                }.accessibilityIdentifier("booru.blacklistSave")
            } }
    }
}

struct BooruMoreView: View {
    let source: any BooruProviding
    @Environment(AppEnvironment.self) private var env
    @Environment(BooruStore.self) private var store
    @State private var chatOpen = false
    var body: some View {
        SettingsHome(booru: true) {
            // The servers and the places they lead come first, as an account does in the system Settings app.
            SettingsPageLink(id: "booru.serversLink") { BooruServersView() } label: {
                Label { Text(L10n.text("Servers")) } icon: { SettingsIconTile(symbol: "server.rack", tint: .blue) }
            }.accessibilityIdentifier("booru.serversLink")
            SettingsPageLink(id: "booru.challengesLink") { ChallengeLibraryView(source: source) } label: {
                Label { Text(L10n.text("Challenge Roulette")) } icon: { SettingsIconTile(symbol: "dice.fill", tint: .purple) }
            }.accessibilityIdentifier("booru.challengesLink")
            // The chatbots open as their own space over everything, with their own dock (§8.1).
            ChatSettingsEntry(open: $chatOpen)
            if !store.servers.isEmpty {
                SettingsPageLink(id: "booru.poolsLink") {
                    if store.selectedServers.count == 1, let server = store.selectedServer { BooruPoolsView(server: server, source: source) }
                    else { BooruPoolServersView(source: source) }
                } label: {
                    Label { Text(L10n.text("Pools")) } icon: { SettingsIconTile(symbol: "rectangle.stack.fill", tint: .brown) }
                }.accessibilityIdentifier("booru.poolsLink")
            }
        }
        .onAppear { env.presentDiscordInvitationIfDue() }
        .chatArea(isPresented: $chatOpen, source: source)
    }
}
