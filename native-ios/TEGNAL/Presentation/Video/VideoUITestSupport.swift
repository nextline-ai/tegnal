#if DEBUG
import UIKit

/// Video mode with made-up videos, for UI tests and screenshots: `--video-ui-test`. Nothing is asked of any website.
enum VideoUITestSupport {
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("--video-ui-test") }
    static let source = VideoFixtureSource()

    /// A picture for a made-up video: a soft two-colour wash, different for each.
    static func picture(_ url: URL) -> UIImage {
        let number = Int(url.lastPathComponent) ?? 0
        let hue = CGFloat((number * 47 + (url.host == "category" ? 180 : 0)) % 360) / 360
        let size = CGSize(width: 640, height: 360)
        return UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor(hue: hue, saturation: 0.55, brightness: 0.75, alpha: 1).cgColor,
                          UIColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.35, alpha: 1).cgColor]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        }
    }
}

extension VideoUITestSupport {
    /// A library to look at: `--video-library-seed` fills Saved, its folders, what was watched, Up Next, who is followed and what Smart learned.
    @MainActor static func seedIfAsked(_ store: VideoStore) {
        // The made-up videos come from a made-up website, connected as a person would connect one.
        // Every fixture run has it, so a test that only passes through video mode sees the library, not the setup screen.
        if ContentUITestSupport.enabled, store.sites.isEmpty, !ProcessInfo.processInfo.arguments.contains("--video-no-site") {
            store.connect(URL(string: "https://www.video.example")!, engine: .tube)
        }
        guard enabled, ProcessInfo.processInfo.arguments.contains("--video-library-seed"), store.saved.isEmpty else { return }
        let travel = store.addFolder("Travel"), music = store.addFolder("Music")
        for index in 0..<9 { store.save(VideoFixtureSource.item(index), folderID: index < 4 ? "" : index < 7 ? travel?.id ?? "" : music?.id ?? "") }
        for index in 20..<26 { store.record(VideoFixtureSource.item(index), position: Double(60 + index * 9), duration: 900) }
        store.record(VideoFixtureSource.item(30), position: 890, duration: 900)
        if ProcessInfo.processInfo.arguments.contains("--video-queue-seed") { for index in 40..<43 { store.enqueue(VideoFixtureSource.item(index)) } }
        for person in VideoFixtureSource.people.prefix(2) { store.toggleFollow(person) }
        store.toggle(VideoTopic(kind: .tag, name: "harbor"))
        store.toggle(VideoTopic(kind: .category, name: "Scenery", ref: "1"))
        store.recordSearch("rooftop"); store.recordSearch("night drive")
        var detail = VideoDetail(item: VideoFixtureSource.item(1))
        detail.tags = ["harbor", "evening"]; detail.categories = [VideoCategory(id: "1", name: "Scenery"), VideoCategory(id: "2", name: "Travel")]
        detail.performers = [VideoFixtureSource.people[2]]
        store.learn(from: detail)
    }
}

actor VideoFixtureSource: VideoProviding {
    nonisolated let playbackHeaders: [String: String] = [:]
    private static let titles = ["Morning light over the harbor", "A walk through the old town", "Rain on the window, late evening", "Summer rooftop session",
                                 "Quiet afternoon in the studio", "Night drive along the coast", "Garden party highlights", "Behind the scenes, part two"]
    static let people = [VideoPerson(kind: .model, slug: "sample-studio", name: "Sample Studio", verified: true, subscribers: "482K", videoCount: "437"),
                                 VideoPerson(kind: .channel, slug: "harbor-films", name: "Harbor Films", verified: true, subscribers: "1.2M", videoCount: "2,104"),
                                 VideoPerson(kind: .pornstar, slug: "mira-sato", name: "Mira Sato", subscribers: "96K", videoCount: "58")]

    static func item(_ index: Int) -> VideoItem {
        let title: String = titles[index % titles.count] + (index >= titles.count ? " \(index / titles.count + 1)" : "")
        let duration: Int = 312 + (index * 97) % 2400
        let views: Int = 12_400 + (index * 318_000) % 9_000_000
        return VideoItem(key: "fixture\(index)", title: title, thumbnailURL: URL(string: "fixture://thumb/\(index)"), previewURL: nil, duration: duration,
                         views: views, rating: 78 + index % 20, uploader: people[index % people.count], added: "\(index % 11 + 1) days ago", isHD: index % 3 == 0)
    }

    func feed(_ request: VideoFeedRequest, page: Int) async throws -> VideoPage {
        try await Task.sleep(for: .milliseconds(120))
        if let catalog = Showcase.catalog, !catalog.videos.isEmpty {
            return VideoPage(items: page == 1 ? catalog.items : [], hasMore: false, total: catalog.videos.count)
        }
        if ProcessInfo.processInfo.arguments.contains("--video-feed-error") { throw VideoError.blocked }
        if case .search(let text) = request.scope, text == "empty" { return VideoPage(items: [], hasMore: false, total: 0) }
        let offset = (page - 1) * 12 + request.sort.rawValue.count * 100
        return VideoPage(items: (0..<12).map { Self.item(offset + $0) }, hasMore: page < 3, total: 36)
    }

    func detail(key: String) async throws -> VideoDetail {
        try await Task.sleep(for: .milliseconds(120))
        if let detail = Showcase.catalog?.detail(key: key) { return detail }
        let index = Int(key.dropFirst("fixture".count)) ?? 0
        if ProcessInfo.processInfo.arguments.contains("--video-removed") { throw VideoError.removed }
        var detail = VideoDetail(item: Self.item(index))
        // A short film bundled with the app stands in for a stream.
        if let film = Bundle.main.urls(forResourcesWithExtension: "mp4", subdirectory: "HomeMedia")?.first ?? Bundle.main.urls(forResourcesWithExtension: "mov", subdirectory: "HomeMedia")?.first {
            detail.streams = [VideoStream(kind: .hls, height: 720, width: 1280, url: film), VideoStream(kind: .hls, height: 480, width: 854, url: film)]
        }
        detail.heat = (0..<60).map { (index: Int) -> Double in
            let wave: Double = abs(sin(Double(index) / 6))
            let lift: Double = (index > 20 && index < 30) ? 1.3 : 0.7
            return min(1, 0.2 + 0.6 * wave * lift)
        }
        detail.chapters = index % 2 == 0 ? [] : [VideoChapter(title: "Opening", start: 0), VideoChapter(title: "Middle", start: 90), VideoChapter(title: "Ending", start: 210)]
        detail.tags = ["sample", "harbor", "evening", "rooftop", "studio"]
        detail.categories = [VideoCategory(id: "1", name: "Scenery"), VideoCategory(id: "2", name: "Travel")]
        detail.performers = [Self.people[2]]
        detail.likes = 838; detail.dislikes = 89
        detail.uploaded = Date(timeIntervalSinceNow: -6 * 86400)
        detail.related = (1...8).map { Self.item(index + $0 * 3) }
        return detail
    }

    func related(_ detail: VideoDetail) async throws -> [VideoItem] { [] }
    func files(_ detail: VideoDetail) async throws -> [VideoStream] {
        detail.streams.prefix(1).map { VideoStream(kind: .mp4, height: 240, width: 426, url: $0.url) }
    }
    func categories() async throws -> [VideoCategory] {
        ["Scenery", "Travel", "Music", "Cooking", "Outdoors", "Studio", "Interviews", "Documentary"].enumerated().map {
            VideoCategory(id: String($0.offset + 1), name: $0.element, imageURL: URL(string: "fixture://category/\($0.offset)"), count: 1200 * ($0.offset + 1))
        }
    }
    func suggestions(_ text: String) async throws -> VideoSuggestions {
        VideoSuggestions(queries: [text + " evening", text + " harbor", text + " studio"], people: Array((Showcase.catalog?.people ?? Self.people).prefix(2)))
    }
    func trending() async throws -> [String] { ["harbor", "rooftop", "night drive"] }
    func profile(_ person: VideoPerson) async throws -> VideoPerson { ((Showcase.catalog?.people ?? []) + Self.people).first { $0.id == person.id } ?? person }
}
#endif
