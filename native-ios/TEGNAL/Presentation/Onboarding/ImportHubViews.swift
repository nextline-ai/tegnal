import SwiftUI
import UniformTypeIdentifiers

// MARK: - What a picked file holds

/// A file or folder picked from another app, recognized by what it holds: a comics library, a comics
/// viewer's own database, or an image viewer's backup. Nobody has to say which kind of app it came from.
enum OtherAppFile: Sendable {
    case comics(OtherAppLibrary)
    case viewerDatabase(ViewerDatabase, URL)
    case images(AnimeBoxesBackup)

    /// Reads `url` far enough to know what it is. A comics viewer's database is checked first, since
    /// it may be hundreds of megabytes and is read in place later; image backups are recognized by a
    /// stricter reader than comics files, so they are tried before them.
    static func recognize(_ url: URL, isFolder: Bool) throws -> OtherAppFile {
        if isFolder { return .comics(try OtherAppImport.read(url)) }
        if let kind = try ViewerDatabase.recognize(url) { return .viewerDatabase(kind, url) }
        let imageError: Error
        do { return .images(try AnimeBoxesBackup.read(url)) } catch { imageError = error }
        do { return .comics(try OtherAppImport.read(url)) }
        catch OtherAppImportError.imageAppBackup { throw imageError }
    }
}

private struct RecognizedFile: Identifiable, Hashable {
    let id = UUID()
    let file: OtherAppFile
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - The import page of viewing mode's onboarding

/// Viewing mode's way in for an existing library: another app's file, or a website account's favorites.
struct ImportHub: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ImportHubArtwork(appeared: appeared)
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.text("Bring Your Library")).font(.largeTitle.bold())
                Text(L10n.text("Pick up where you left off. Bring in a backup from the app you used before, or the favorites of your website account."))
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 14) {
                NavigationLink { OtherAppFileImportView() } label: {
                    ImportChoiceCard(symbol: "square.and.arrow.down.on.square.fill", colors: [.blue, .indigo],
                                     title: "Import from Another App",
                                     detail: "Choose a backup or export. TEGNAL works out whether it holds comics or images and shows what’s inside first.") {
                        FlowLayout(spacing: 6) {
                            ForEach([".db", ".json", ".abbj", ".tachibk", ".html", ".txt"], id: \.self) { FormatChip(text: $0) }
                        }
                    }
                }
                .buttonStyle(ImportCardButtonStyle())
                .accessibilityIdentifier("onboarding.appImport")
                NavigationLink { WebsiteImportView() } label: {
                    ImportChoiceCard(symbol: "person.crop.circle.badge.checkmark", colors: [.orange, .pink],
                                     title: "Import from a Website",
                                     detail: "Sign in to a website and your account’s favorites come in as folders, then stay in step with the website.") {
                        ConnectedSitesSummary()
                    }
                }
                .buttonStyle(ImportCardButtonStyle())
                .accessibilityIdentifier("onboarding.websiteImport")
            }
            Label(L10n.text("Your password is never kept. Only the sign-in stays, on this device."), systemImage: "lock.fill")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .onAppear {
            guard !appeared else { return }
            if reduceMotion { appeared = true } else { withAnimation(.spring(duration: 0.8, bounce: 0.35).delay(0.1)) { appeared = true } }
        }
    }
}

/// A picture of a library arriving: the import tile in the middle, comics, images and a website around it.
private struct ImportHubArtwork: View {
    let appeared: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(LinearGradient(colors: [Color.blue.opacity(0.16), Color.purple.opacity(0.10), Color.orange.opacity(0.12)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(Color.blue.opacity(0.22)).frame(width: 140).blur(radius: 40).offset(x: -90, y: -30)
            Circle().fill(Color.pink.opacity(0.20)).frame(width: 120).blur(radius: 40).offset(x: 100, y: 40)
            GradientTile(symbol: "book.fill", colors: [.orange, .pink], size: 52)
                .rotationEffect(.degrees(appeared ? -12 : 0))
                .offset(x: appeared ? -96 : 0, y: appeared ? -18 : 0)
                .opacity(appeared ? 1 : 0)
            GradientTile(symbol: "photo.fill", colors: [.pink, .purple], size: 52)
                .rotationEffect(.degrees(appeared ? 10 : 0))
                .offset(x: appeared ? 96 : 0, y: appeared ? -22 : 0)
                .opacity(appeared ? 1 : 0)
            GradientTile(symbol: "globe", colors: [.teal, .blue], size: 40)
                .rotationEffect(.degrees(appeared ? 8 : 0))
                .offset(x: appeared ? 62 : 0, y: appeared ? 46 : 0)
                .opacity(appeared ? 1 : 0)
            GradientTile(symbol: "doc.fill", colors: [.mint, .teal], size: 40)
                .rotationEffect(.degrees(appeared ? -8 : 0))
                .offset(x: appeared ? -60 : 0, y: appeared ? 48 : 0)
                .opacity(appeared ? 1 : 0)
            GradientTile(symbol: "tray.and.arrow.down.fill", colors: [.blue, .indigo], size: 84)
                .scaleEffect(appeared ? 1 : 0.85)
        }
        .frame(height: 170)
        .accessibilityHidden(true)
    }
}

/// A rounded square filled with a gradient and a white symbol, the icon of each way in.
struct GradientTile: View {
    let symbol: String
    let colors: [Color]
    var size: CGFloat = 48

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5)
            }
            .overlay { Image(systemName: symbol).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(.white) }
            .frame(width: size, height: size)
            .shadow(color: (colors.last ?? .black).opacity(0.28), radius: size * 0.16, y: size * 0.08)
    }
}

/// One way in: its icon, what it does, and a line of detail under it.
private struct ImportChoiceCard<Footer: View>: View {
    let symbol: String
    let colors: [Color]
    let title: String
    let detail: String
    @ViewBuilder var footer: Footer

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                GradientTile(symbol: symbol, colors: colors, size: 50)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text(title)).font(.headline).foregroundStyle(.primary)
                    Text(L10n.text(detail)).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary).padding(.top, 4)
            }
            footer.padding(.leading, 64)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
                .overlay(alignment: .topLeading) {
                    Circle().fill((colors.first ?? .blue).opacity(0.14)).frame(width: 180).blur(radius: 46).offset(x: -60, y: -80)
                }
                .clipShape(shape)
        }
        .contentShape(shape)
    }
}

private struct ImportCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

private struct FormatChip: View {
    let text: String
    var body: some View {
        Text(text).font(.caption.monospaced().weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }
}

/// The websites connected so far, as small badges, and how many are signed in.
private struct ConnectedSitesSummary: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(BooruStore.self) private var booru

    var body: some View {
        let _ = env.comicSitesRevision
        let comics = ComicSites.all
        let videos = VideoStore.shared.sites
        let names = comics + booru.servers.map(\.displayName) + videos.map(\.domain)
        let signedIn = comics.filter { site in SiteAccount.isSignedIn(host: SiteScope.$site.withValue(site) { MangaUrls.configuredHost }) }.count
            + booru.servers.filter { env.booruAccounts.identity($0) != nil }.count
            + (VideoAccount.isSignedIn && VideoStore.shared.selectedSite != nil ? 1 : 0)
        if names.isEmpty {
            Label(L10n.text("Connect a website, then sign in to it here."), systemImage: "link").font(.caption).foregroundStyle(.secondary)
        } else {
            HStack(spacing: 8) {
                HStack(spacing: -8) {
                    ForEach(Array(names.prefix(4).enumerated()), id: \.offset) { index, name in
                        SiteMonogram(name: name, colors: index < comics.count ? [.orange, .pink] : index < comics.count + booru.servers.count ? [.pink, .purple] : [.red, .orange], size: 26)
                            .overlay(Circle().strokeBorder(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2))
                    }
                }
                Text(signedIn > 0
                     ? L10n.text("%@ websites connected", String(names.count)) + " · " + L10n.text("%@ signed in", String(signedIn))
                     : L10n.text("%@ websites connected", String(names.count)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// A website's first letter in a gradient circle.
private struct SiteMonogram: View {
    let name: String
    let colors: [Color]
    var size: CGFloat = 40

    private var letter: String {
        var text = name.lowercased()
        for prefix in ["https://", "http://", "www."] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        return text.first.map { String($0).uppercased() } ?? "?"
    }

    var body: some View {
        Circle().fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay { Text(letter).font(.system(size: size * 0.44, weight: .bold, design: .rounded)).foregroundStyle(.white) }
            .frame(width: size, height: size)
    }
}

/// The title of a pushed import page: its icon, its name and what it does.
private struct ImportPageHeader: View {
    let symbol: String
    let colors: [Color]
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GradientTile(symbol: symbol, colors: colors, size: 64)
            Text(L10n.text(title)).font(.title.bold())
            Text(L10n.text(detail)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Another app's file

/// One button for every other app's file: what the file holds decides whether it goes to the comics
/// library or the image library, and the matching preview opens before anything is imported.
struct OtherAppFileImportView: View {
    @State private var picker: UTType?
    @State private var reading = false
    @State private var error: String?
    @State private var recognized: RecognizedFile?
    @State private var task: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ImportPageHeader(symbol: "square.and.arrow.down.on.square.fill", colors: [.blue, .indigo],
                                 title: "Import from Another App",
                                 detail: "Choose a file from the app you used before. Whether it holds comics or images, TEGNAL recognizes it and shows what’s inside before importing.")
                dropZone
                Button { choose(.folder) } label: {
                    Label(L10n.text("Choose Download Folder"), systemImage: "folder.badge.plus").frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.bordered).controlSize(.large).buttonBorderShape(.capsule)
                .disabled(reading).accessibilityIdentifier("otherAppFile.chooseFolder")
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline).foregroundStyle(.orange)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .accessibilityIdentifier("otherAppFile.error")
                }
                kinds
            }
            .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: Binding(get: { picker != nil }, set: { if !$0 { picker = nil } }), allowedContentTypes: [picker ?? .item]) { outcome in
            let isFolder = picker == .folder
            if case .success(let url) = outcome { read(url, isFolder: isFolder) }
            else if case .failure(let failure) = outcome { error = failure.localizedDescription }
        }
        .navigationDestination(item: $recognized) { destination($0.file) }
    }

    private var dropZone: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return Button { choose(.item) } label: {
            VStack(spacing: 12) {
                ZStack {
                    Circle().fill(Color.accentColor.opacity(0.12)).frame(width: 76, height: 76)
                    if reading { ProgressView().controlSize(.large) }
                    else { Image(systemName: "doc.badge.plus").font(.system(size: 30, weight: .medium)).foregroundStyle(.tint) }
                }
                Text(L10n.text(reading ? "Reading the File…" : "Choose File")).font(.headline).foregroundStyle(.primary)
                Text(L10n.text("Backups, exports, databases and link lists")).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 30).padding(.horizontal, 16)
            .background(shape.fill(Color(uiColor: .secondarySystemGroupedBackground)))
            .overlay(shape.strokeBorder(Color.accentColor.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [7, 6])))
            .contentShape(shape)
        }
        .buttonStyle(ImportCardButtonStyle())
        .disabled(reading)
        .accessibilityIdentifier("otherAppFile.choose")
    }

    /// What can be picked, for comics and for images.
    private var kinds: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("Files TEGNAL Recognizes")).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                kind(symbol: AppMode.manga.icon + ".fill", colors: [.orange, .pink], title: "Other Comics Viewer",
                     formats: [".db", ".json", ".tachibk", ".html", ".txt", "user.db", "data.db"])
                Divider().padding(.leading, 62)
                kind(symbol: AppMode.booru.icon + ".fill", colors: [.pink, .purple], title: "Other Image Viewer",
                     formats: [".abbj", ".json", ".db"])
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            Text(L10n.text("Works and images already in your library keep their information and folders."))
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
    }

    private func kind(symbol: String, colors: [Color], title: String, formats: [String]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            GradientTile(symbol: symbol, colors: colors, size: 34)
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text(title)).font(.subheadline.weight(.semibold))
                FlowLayout(spacing: 6) { ForEach(formats, id: \.self) { FormatChip(text: $0) } }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }

    @ViewBuilder private func destination(_ file: OtherAppFile) -> some View {
        switch file {
        case .comics(let library): OtherAppImportView(library: library)
        case .viewerDatabase(let kind, let url): OtherAppImportView(database: (kind, url))
        case .images(let backup): AnimeBoxesImportView(backup: backup)
        }
    }

    private func choose(_ type: UTType) {
        #if DEBUG
        if type == .item, ProcessInfo.processInfo.arguments.contains("--booru-import-test"),
           let backup = try? AnimeBoxesBackup.parse(BooruUITestSupport.importFixture) {
            recognized = RecognizedFile(file: .images(backup))
            return
        }
        #endif
        error = nil
        picker = type
    }

    private func read(_ url: URL, isFolder: Bool) {
        task?.cancel(); reading = true; error = nil
        task = Task {
            do {
                let file = try await Task.detached(priority: .userInitiated) { try OtherAppFile.recognize(url, isFolder: isFolder) }.value
                try Task.checkCancellation()
                recognized = RecognizedFile(file: file)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            reading = false
        }
    }
}

// MARK: - A website's account

/// Every connected website with its sign-in. Signing in reads the account's favorites and asks how
/// they come in, right here; from then on the website and its folders keep the same favorites.
struct WebsiteImportView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(BooruStore.self) private var booru
    @State private var connecting = false

    var body: some View {
        let _ = env.comicSitesRevision
        let comics = ComicSites.all
        let servers = booru.servers
        let videos = VideoStore.shared.sites
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ImportPageHeader(symbol: "person.crop.circle.badge.checkmark", colors: [.orange, .pink],
                                 title: "Import from a Website",
                                 detail: "Sign in to a website you use, and the favorites of your account come into the app as folders.")
                steps
                if comics.isEmpty && servers.isEmpty && videos.isEmpty {
                    empty
                } else {
                    if !comics.isEmpty {
                        group("Comics Mode") {
                            ForEach(Array(comics.enumerated()), id: \.element) { index, site in
                                if index > 0 { Divider().padding(.leading, 68) }
                                ComicSiteImportRow(site: site)
                            }
                        }
                    }
                    if !servers.isEmpty {
                        group("Image Mode") {
                            ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                                if index > 0 { Divider().padding(.leading, 68) }
                                BooruServerImportRow(server: server)
                            }
                        }
                    }
                    if !videos.isEmpty {
                        group("Video Mode") {
                            ForEach(Array(videos.enumerated()), id: \.element.id) { index, site in
                                if index > 0 { Divider().padding(.leading, 68) }
                                VideoSiteImportRow(site: site)
                            }
                        }
                    }
                    Button { connecting = true } label: {
                        Label(L10n.text("Connect Another Website"), systemImage: "plus").frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered).controlSize(.large).buttonBorderShape(.capsule)
                    .accessibilityIdentifier("websiteImport.connect")
                }
                Label(L10n.text("Your password is never kept. Only the sign-in stays, on this device."), systemImage: "lock.fill")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
            // How a comics website's favorites start syncing, asked here rather than after leaving.
            .appSheet(item: Binding(get: { env.favoriteSetupOffer }, set: { _ in })) { offer in
                SiteFavoritesSetupSheet(offer: offer, env: env)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .appSheet(item: Binding(get: { env.favoriteSetupOffer == nil ? env.booruAccounts.setupOffer : nil }, set: { _ in })) { offer in
            SiteFavoritesSetupSheet(offer: offer, sync: env.booruAccounts)
        }
        .appSheet(isPresented: $connecting) { WebsiteConnectionEditor(server: nil) }
        .onAppear { env.favoriteSetupShownInPlace += 1 }
        .onDisappear { env.favoriteSetupShownInPlace -= 1 }
        .accessibilityIdentifier("websiteImport")
    }

    /// Sign in, choose how the favorites come in, and the folders stay in step.
    private var steps: some View {
        HStack(alignment: .top, spacing: 0) {
            step(1, symbol: "person.crop.circle", title: "Sign In")
            connector
            step(2, symbol: "checklist", title: "Choose How")
            connector
            step(3, symbol: "folder.fill", title: "Folders Stay in Sync")
        }
        .padding(.vertical, 16).padding(.horizontal, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func step(_ number: Int, symbol: String, title: String) -> some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Circle().fill(Color.accentColor.opacity(0.12)).frame(width: 46, height: 46)
                    .overlay { Image(systemName: symbol).font(.system(size: 19, weight: .semibold)).foregroundStyle(.tint) }
                Text("\(number)").font(.caption2.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 18, height: 18).background(Color.accentColor, in: Circle()).offset(x: 4, y: -2)
            }
            Text(L10n.text(title)).font(.caption.weight(.medium)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var connector: some View {
        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary).padding(.top, 16)
    }

    private func group<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text(title)).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase).padding(.leading, 4)
            VStack(spacing: 0) { rows() }
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "network").font(.system(size: 34, weight: .medium)).foregroundStyle(.tint)
            Text(L10n.text("No Websites Yet")).font(.headline)
            Text(L10n.text("Connect a comics or image website first, then sign in to it here."))
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { connecting = true } label: {
                Label(L10n.text("Enter Website Address"), systemImage: "plus.circle").padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .accessibilityIdentifier("websiteImport.add")
        }
        .frame(maxWidth: .infinity).padding(24)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// One website in the list: its badge, its name, where its account stands, and the next step.
private struct WebsiteImportRow<Action: View>: View {
    let name: String
    let colors: [Color]
    let status: String
    var statusSymbol: String?
    var statusColor: Color = .secondary
    @ViewBuilder var action: Action

    var body: some View {
        HStack(spacing: 12) {
            SiteMonogram(name: name, colors: colors)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    if let statusSymbol { Image(systemName: statusSymbol) }
                    Text(status)
                }
                .font(.caption).foregroundStyle(statusColor)
            }
            Spacer(minLength: 8)
            action
        }
        .padding(.vertical, 12).padding(.horizontal, 14)
        .accessibilityElement(children: .contain)
    }
}

/// A capsule button for a row's next step.
private struct RowActionButton: View {
    let title: String
    var busy = false
    let action: () -> Void

    var body: some View {
        if busy { ProgressView().padding(.horizontal, 12) }
        else {
            Button(L10n.text(title), action: action)
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
        }
    }
}

/// A connected comics website: signing in on the website's own page, or with a browser's cookies.
private struct ComicSiteImportRow: View {
    let site: String
    @Environment(AppEnvironment.self) private var env
    @State private var signingIn = false
    @State private var pastingCookies = false
    @State private var revision = 0
    @State private var requesting = false
    @State private var unread = false
    /// While the website is first read for its sign-in page.
    @State private var checking = true

    private func scoped<T>(_ body: () -> T) -> T { SiteScope.$site.withValue(site, operation: body) }
    private var host: String { scoped { MangaUrls.configuredHost } }
    private var signedIn: Bool { _ = revision; _ = env.siteAccountSignedIn; return SiteAccount.isSignedIn(host: host) }
    private var refused: Bool { _ = revision; return SiteAccount.refusesAccess(host: host) }
    private var resolved: Bool { _ = revision; return scoped { MangaUrls.hasResolvedBackend } }
    /// Whether the website keeps favorites for an account at all.
    private var keepsFavorites: Bool { _ = revision; return scoped { !MangaUrls.hasResolvedBackend || MangaUrls.backend.keepsFavorites || MangaUrls.usesAccount } }
    private var synced: Bool { _ = env.favoriteFoldersRevision; return SiteFavoriteFolders.shared.state(for: site) != nil }
    private var usesSiteSession: Bool { _ = revision; return scoped { MangaUrls.usesSiteSession } }
    private var canSignIn: Bool { _ = revision; return scoped { MangaUrls.signInURL } != nil }

    var body: some View {
        row
            .appSheet(isPresented: $signingIn) { SiteSignInView(site: site) { env.siteSignInFinished(site: site); revision += 1 } }
            .appSheet(isPresented: $pastingCookies) { SiteCookieSignInView(site: site) { revision += 1 } }
            .onReceive(NotificationCenter.default.publisher(for: SiteAccount.didChange).receive(on: RunLoop.main)) { _ in revision += 1 }
            .task(id: "\(site)-\(signedIn)") {
                // A website added a moment ago names its sign-in page on its own pages.
                defer { checking = false }
                guard !resolved else { return }
                await SiteScope.$site.withValue(site) { await MangaUrls.resolveBackend() }
                revision += 1
            }
            .accessibilityIdentifier("websiteImport.site.\(site)")
    }

    @ViewBuilder private var row: some View {
        if !keepsFavorites && !signedIn {
            WebsiteImportRow(name: site, colors: [.orange, .pink], status: L10n.text("No account needed")) { EmptyView() }
        } else if !signedIn {
            WebsiteImportRow(name: site, colors: [.orange, .pink], status: L10n.text("Not Signed In")) {
                if checking && !resolved { ProgressView().padding(.horizontal, 12) }
                else if usesSiteSession {
                    RowActionButton(title: "Sign In") { signingIn = true }.disabled(!canSignIn)
                        .accessibilityIdentifier("websiteImport.signIn")
                } else {
                    Menu {
                        Button(L10n.text("Sign In to Website"), systemImage: "person.crop.circle") { signingIn = true }.disabled(!canSignIn)
                        Button(L10n.text("Sign In with Cookies"), systemImage: "doc.on.clipboard") { pastingCookies = true }
                    } label: {
                        Text(L10n.text("Sign In")).font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                    } primaryAction: {
                        if canSignIn { signingIn = true } else { pastingCookies = true }
                    }
                    .accessibilityIdentifier("websiteImport.signIn")
                }
            }
        } else if refused {
            WebsiteImportRow(name: site, colors: [.orange, .pink], status: L10n.text("Signed In, No Access Yet"),
                             statusSymbol: "exclamationmark.circle.fill", statusColor: .orange) { EmptyView() }
        } else if synced {
            WebsiteImportRow(name: site, colors: [.orange, .pink], status: L10n.text("Favorites in Sync with Folders"),
                             statusSymbol: "checkmark.circle.fill", statusColor: .green) { EmptyView() }
        } else {
            WebsiteImportRow(name: site, colors: [.orange, .pink],
                             status: L10n.text(unread ? "Couldn’t read the favorites. Try again later." : "Signed In"),
                             statusSymbol: unread ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                             statusColor: unread ? .orange : .green) {
                RowActionButton(title: "Import Favorites", busy: requesting) {
                    requesting = true; unread = false
                    Task {
                        await env.setUpSiteFavorites(site: site, requested: true)
                        unread = env.favoriteSetupOffer?.site != site && SiteFavoriteFolders.shared.state(for: site) == nil
                        requesting = false
                    }
                }
                .accessibilityIdentifier("websiteImport.importFavorites")
            }
        }
    }
}

/// A connected image server: signing in on the server's own page.
private struct BooruServerImportRow: View {
    let server: BooruServer
    @Environment(AppEnvironment.self) private var env
    @State private var signingIn = false
    @State private var requesting = false
    @State private var failure: String?

    var body: some View {
        let sync = env.booruAccounts
        Group {
            if sync.identity(server) == nil {
                WebsiteImportRow(name: server.displayName, colors: [.pink, .purple], status: L10n.text("Not Signed In")) {
                    RowActionButton(title: "Sign In") { signingIn = true }
                        .accessibilityIdentifier("websiteImport.signIn")
                }
            } else if sync.state(server) != nil {
                WebsiteImportRow(name: server.displayName, colors: [.pink, .purple], status: L10n.text("Favorites in Sync with Folders"),
                                 statusSymbol: "checkmark.circle.fill", statusColor: .green) { EmptyView() }
            } else {
                WebsiteImportRow(name: server.displayName, colors: [.pink, .purple], status: failure ?? L10n.text("Signed In"),
                                 statusSymbol: failure == nil ? "checkmark.circle.fill" : "exclamationmark.circle.fill",
                                 statusColor: failure == nil ? .green : .orange) {
                    RowActionButton(title: "Import Favorites", busy: requesting) {
                        requesting = true; failure = nil
                        Task {
                            do { try await sync.setUpSync(server, requested: true) }
                            catch { failure = BooruConnectionMessage.describe(error) }
                            requesting = false
                        }
                    }
                    .accessibilityIdentifier("websiteImport.importFavorites")
                }
            }
        }
        .appSheet(isPresented: $signingIn, onDismiss: {
            // A sign-in page closed by hand may still have signed the account in.
            Task { await sync.discover(server, force: true) }
        }) { BooruSignInView(server: server) }
        .task(id: server.id) { await sync.discover(server) }
        .accessibilityIdentifier("websiteImport.server.\(server.id)")
    }
}

/// A connected video website: signing in on its own page, then bringing its account's favorites in.
/// The account belongs to the website being browsed, so signing in to another one chooses it.
private struct VideoSiteImportRow: View {
    let site: VideoSite
    @State private var signingIn = false
    @State private var signedIn = false
    @State private var importing = false
    @State private var message: String?
    @State private var failed = false
    private var store: VideoStore { .shared }
    private var isChosen: Bool { store.selectedSite?.id == site.id }

    var body: some View {
        Group {
            if !signedIn {
                WebsiteImportRow(name: site.domain, colors: [.red, .orange], status: L10n.text("Not Signed In")) {
                    RowActionButton(title: "Sign In") { store.select(site); signingIn = true }
                        .accessibilityIdentifier("websiteImport.signIn")
                }
            } else {
                WebsiteImportRow(name: site.domain, colors: [.red, .orange], status: message ?? L10n.text("Signed In"),
                                 statusSymbol: failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                                 statusColor: failed ? .orange : .green) {
                    RowActionButton(title: "Import Favorites", busy: importing) {
                        importing = true; message = nil; failed = false
                        Task {
                            do {
                                let result = try await VideoAccountImport.run(folderName: L10n.text("video.account.favoritesFolder"))
                                message = L10n.text("video.account.imported", String(result.videos), String(result.people))
                            } catch {
                                message = VideoText.message(error as? VideoError ?? .blocked).detail; failed = true
                            }
                            importing = false
                        }
                    }
                    .accessibilityIdentifier("websiteImport.importFavorites")
                }
            }
        }
        .appSheet(isPresented: $signingIn) { VideoSignInView { } }
        .onAppear { signedIn = isChosen && VideoAccount.isSignedIn }
        .onReceive(NotificationCenter.default.publisher(for: VideoAccount.didChange).receive(on: RunLoop.main)) { _ in
            signedIn = isChosen && VideoAccount.isSignedIn
        }
        .onChange(of: store.selectedSiteID) { signedIn = isChosen && VideoAccount.isSignedIn }
        .accessibilityIdentifier("websiteImport.video.\(site.id)")
    }
}
