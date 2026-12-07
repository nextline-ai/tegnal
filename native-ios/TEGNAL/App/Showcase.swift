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
///   whose image addresses are `https://showcase.invalid/<file>`) and those files. The pictures are never bundled into the app or the repository.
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
