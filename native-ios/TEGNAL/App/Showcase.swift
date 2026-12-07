#if DEBUG
import SwiftUI

/// Showcase capture: screenshots for the stores, the website and social posts (`native-ios/scripts/showcase`).
///
/// Only a Debug build started with `--showcase=<scene>` (always alongside a UI test fixture argument such as `--booru-ui-test`)
/// turns this on, so a Debug install run from Xcode behaves exactly as before. It never touches a real library: the fixture
/// environment it adjusts is in memory, and its own preferences live in a suite of their own.
///
/// Arguments:
/// - `--showcase=<scene>`: the scene id from `scenes.json`, for scene-specific seeding.
/// - `--showcase-language=ko|en|ja`, `--showcase-theme=dark|light`.
/// - `--showcase-assets=<folder>`: a folder on the Mac holding `library.json` or `library-<language>.json` (an image-mode backup
///   whose image addresses are `https://showcase.invalid/<file>`) and those files, plus `catalog-<language>.json`: the works comics mode
///   and the videos video mode show (`ShowcaseCatalog`). The pictures are never bundled into the app or the repository.
enum Showcase {
    static let host = "showcase.invalid"
    private static var arguments: [String] { ProcessInfo.processInfo.arguments }
    private static func value(_ name: String) -> String? {
        arguments.first { $0.hasPrefix("--showcase\(name)=") }.map { String($0.dropFirst(name.count + 11)) }
    }
    static var enabled: Bool { scene != nil }
    static var scene: String? { value("") }
    static var language: String? { value("-language") }
    static var theme: AppTheme? { value("-theme").flatMap(AppTheme.init(rawValue:)) }
    static var assets: URL? { value("-assets").map { URL(fileURLWithPath: $0, isDirectory: true) } }

    /// The image library the scene shows, when an assets folder was given.
    /// `library-<language>.json` when there is one (folder names in that language), `library.json` otherwise.
    static let library: BooruBackup? = assets.flatMap { folder in
        [language.map { "library-\($0).json" }, "library.json"].compactMap { $0 }
            .lazy.compactMap { try? BooruBackup.read(folder.appendingPathComponent($0)) }.first
    }
    static var posts: [BooruPost] { library?.favorites.map(\.post) ?? [] }

    /// The comics and videos the scene shows, when the assets folder has them.
    static let catalog: ShowcaseCatalog? = assets.flatMap { folder in
        [language.map { "catalog-\($0).json" }, "catalog-en.json"].compactMap { $0 }.lazy
            .compactMap { try? JSONDecoder().decode(ShowcaseCatalog.self, from: Data(contentsOf: folder.appendingPathComponent($0))) }.first
    }
    static func file(_ name: String) -> URL? { assets?.appendingPathComponent(name) }

    /// `comic-text/` in the assets folder: the comic text models compiled for the simulator (`build_assets.py`), put where a
    /// download would leave them, so AI translation reads the showcase pages with the real detector and recognizer.
    /// Runs before anything reads the installed set (with `--comic-text-models-test`, which keeps Vision out of the way).
    static func installComicTextModels() {
        guard enabled, arguments.contains("--comic-text-models-test"), let models = file("comic-text"),
              FileManager.default.fileExists(atPath: models.appendingPathComponent("installed.json").path) else { return }
        let manager = FileManager.default, current = ComicTextModelFiles.directory.appendingPathComponent("current", isDirectory: true)
        try? manager.createDirectory(at: ComicTextModelFiles.directory, withIntermediateDirectories: true)
        try? manager.removeItem(at: current)
        try? manager.copyItem(at: models, to: current)
    }

    /// AI translation in a showcase scene: the lines the recognizer read, answered from `catalog.translations` (written for
    /// the showcase work, by its Japanese text) after a pause like a server's, so every step shows. No server is asked.
    /// Lines with no prepared translation are written to `ocr-lines.txt` in the assets folder, to add them.
    static var translator: (@MainActor ([String], String, [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation?)? {
        guard enabled, let catalog, let translations = catalog.translations, !translations.isEmpty else { return nil }
        return { sources, _, _ in
            try await Task.sleep(for: .seconds(1.6))
            var missing: [String] = []
            let entries = sources.enumerated().compactMap { offset, source -> (id: Int, text: String)? in
                guard let text = ShowcaseCatalog.translation(of: source, in: translations) else { missing.append(source); return nil }
                return (id: offset + 1, text: text)
            }
            if let log = file("ocr-lines.txt") {
                let lines = sources.map { source in (missing.contains(source) ? "MISSING\t" : "ok\t") + source }.joined(separator: "\n") + "\n---\n"
                if let handle = try? FileHandle(forWritingTo: log) { handle.seekToEndOfFile(); handle.write(Data(lines.utf8)); try? handle.close() }
                else { try? Data(lines.utf8).write(to: log) }
            }
            return ReaderImprovedTranslation(entries: entries, terms: [])
        }
    }

    /// A showcase picture's bytes, for an address of the showcase host.
    static func data(_ url: URL?) -> Data? {
        guard let url, url.host == host, let assets else { return nil }
        return try? Data(contentsOf: assets.appendingPathComponent(url.lastPathComponent))
    }

    /// Applied last, over the fixture environment the other test arguments built.
    @MainActor static func apply(_ env: AppEnvironment) {
        guard enabled else { return }
        if let language { env.appLanguage = language }
        if let library {
            try? env.booru.restoreBackup(library)
            try? env.booru.refresh()
        }
        if let theme {
            let mode = env.mode
            for each in [AppMode.manga, .video, .booru] { env.mode = each; env.appTheme = theme }
            env.mode = mode
        }
        // Reminders and one-time notices would cover the screen being shown.
        ReaderPreferences.defaults.set(true, forKey: "onboarding.importReminderDismissed")
        ReaderPreferences.booruDefaults.set(true, forKey: "reader.helpHidden")
        ReaderPreferences.booruDefaults.set("general", forKey: "booru.rating")
    }
}

/// Comics and videos made for the showcase (`build_assets.py`): one Japanese work with pages, covers of eleven more,
/// and videos whose start frames are their thumbnails, all playing one clip.
struct ShowcaseCatalog: Decodable, Sendable {
    struct Page: Decodable, Sendable { let file: String; let width: Int; let height: Int }
    struct Work: Decodable, Sendable { let id: Int64; let title: String; let artists: [String]; let tags: [String]; let pages: [Page] }
    struct Channel: Decodable, Sendable { let slug: String; let name: String; let subscribers: String }
    struct Video: Decodable, Sendable {
        let key: String; let title: String; let thumbnail: String; let clip: String
        let duration: Int; let views: Int; let rating: Int; let channel: Channel; let added: String
    }
    let comics: [Work]
    let videos: [Video]
    /// The showcase work's lines in the scene's language, by their Japanese text.
    let translations: [String: String]?

    /// The prepared translation of a line as the recognizer read it: the same text without spaces and punctuation, or
    /// failing that the closest line by shared character pairs (a misread letter or two still finds its line).
    static func translation(of source: String, in translations: [String: String]) -> String? {
        func plain(_ text: String) -> String { String(text.filter { $0.isLetter || $0.isNumber }) }
        func pairs(_ text: String) -> Set<String> {
            let characters = Array(text)
            return characters.count < 2 ? Set([text]) : Set((0..<characters.count - 1).map { String(characters[$0...$0 + 1]) })
        }
        let read = plain(source)
        guard !read.isEmpty else { return nil }
        if let exact = translations.first(where: { plain($0.key) == read }) { return exact.value }
        let readPairs = pairs(read)
        let scored = translations.map { key, value -> (Double, String) in
            let keyPairs = pairs(plain(key))
            return (2 * Double(readPairs.intersection(keyPairs).count) / Double(readPairs.count + keyPairs.count), value)
        }
        guard let best = scored.max(by: { $0.0 < $1.0 }), best.0 >= 0.5 else { return nil }
        return best.1
    }

    func work(_ id: Int64) -> Work? { comics.first { $0.id == id } }

    func gallery(_ work: Work) -> NativeGallery {
        NativeGallery(id: work.id, title: work.title, artists: work.artists, language: "japanese", type: "manga", tags: work.tags,
                      pages: work.pages.enumerated().map { index, page in
                          GalleryPage(hash: String(format: "%064llx", work.id * 100 + Int64(index + 1)), name: "\(index + 1).png",
                                      width: page.width, height: page.height, hasAVIF: false)
                      })
    }

    /// A page's bytes; `page.name` is its number in the work, as `gallery` named it.
    func image(_ page: GalleryPage, galleryID: Int64) -> Data? {
        guard let work = work(galleryID), let number = Int(page.name.prefix { $0.isNumber }), work.pages.indices.contains(number - 1),
              let url = Showcase.file(work.pages[number - 1].file) else { return nil }
        return try? Data(contentsOf: url)
    }

    func person(_ channel: Channel) -> VideoPerson {
        VideoPerson(kind: .channel, slug: channel.slug, name: channel.name, verified: true, subscribers: channel.subscribers)
    }

    func item(_ video: Video) -> VideoItem {
        VideoItem(key: video.key, title: video.title, thumbnailURL: URL(string: "https://\(Showcase.host)/\(video.thumbnail)"), previewURL: nil,
                  duration: video.duration, views: video.views, rating: video.rating, uploader: person(video.channel), added: video.added, isHD: true)
    }

    var items: [VideoItem] { videos.map(item) }
    var people: [VideoPerson] {
        videos.reduce(into: [VideoPerson]()) { people, video in
            if !people.contains(where: { $0.slug == video.channel.slug }) { people.append(person(video.channel)) }
        }
    }

    func detail(key: String) -> VideoDetail? {
        guard let index = videos.firstIndex(where: { $0.key == key }) else { return nil }
        let video = videos[index]
        var detail = VideoDetail(item: item(video))
        if let clip = Showcase.file(video.clip) { detail.streams = [VideoStream(kind: .mp4, height: 550, width: 978, url: clip)] }
        detail.tags = ["slow living", "relaxing", "4k"]
        detail.categories = [VideoCategory(id: "1", name: "Lifestyle")]
        detail.uploaded = Date(timeIntervalSinceNow: -Double(index % 9 + 1) * 86400)
        detail.likes = 2_400 + index * 310
        detail.dislikes = 12 + index
        detail.related = items.filter { $0.key != key }
        return detail
    }
}

/// The showcase library as an image site: searches match its tags, nothing else exists.
struct ShowcaseBooruSource: BooruProviding {
    func posts(server: BooruServer, query: String, page: Int) async throws -> BooruBatch {
        let tags = query.split(separator: " ").map(String.init).filter { !$0.contains(":") }
        let posts = Showcase.posts.filter { post in tags.allSatisfy { post.tags.contains($0) } }
        return .init(posts: page == 0 ? posts : [], hasMore: false)
    }
    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] {
        let tags = Set(Showcase.posts.flatMap(\.tags)).filter { $0.hasPrefix(token) }.sorted()
        return tags.map { name in .init(name: name, count: Showcase.posts.filter { $0.tags.contains(name) }.count, category: 0) }
    }
    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] { [] }
    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch { .init(posts: [], hasMore: false) }
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] { [] }
}
#endif
