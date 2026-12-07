import XCTest
import UIKit
@testable import TEGNAL

/// Folders on this device connected as a comics site or an image server: what is read from them,
/// how their numbers stay apart from websites', and that nothing of theirs leaves the device.
final class LocalFolderTests: XCTestCase {
    private var root: URL!
    private var added: [String] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("local-folder-\(UUID().uuidString)/Library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for id in added { LocalFolders.remove(id: id) }
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func image(_ path: String, width: Int = 40, height: Int = 60, age: TimeInterval = 0) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    private func connect(_ kind: LocalFolder.Kind) throws -> LocalFolder {
        let folder = try LocalFolders.add(root, kind: kind)
        added.append(folder.id)
        return folder
    }

    func testEachFolderOfImagesIsOneComicWithPagesInFinderOrder() async throws {
        try image("Artist A/Work One/10.png", age: 100)
        try image("Artist A/Work One/2.png", age: 100)
        try image("Artist A/Work One/1.png", age: 100)
        try image("Work Two/001.png", width: 80, height: 30, age: 10)
        try Data("notes".utf8).write(to: root.appendingPathComponent("Work Two/readme.txt"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Empty"), withIntermediateDirectories: true)

        let folder = try connect(.comics)
        XCTAssertTrue(LocalFolders.isSite(folder.siteKey))
        XCTAssertTrue(AppEnvironment.supportsComicsAddress(folder.siteKey), "A folder's key is accepted where a website's address is")
        let source = try XCTUnwrap(LocalFolderContent.for(folder.siteKey))

        let list = try await source.list(GalleryQuery(language: "korean"), offset: 0, count: 24)
        XCTAssertEqual(list.ids.count, 2, "Only folders that hold images are works")
        XCTAssertFalse(list.hasMore)
        let newest = try await source.gallery(list.ids[0])
        XCTAssertEqual(newest.title, "Work Two", "Newest first")
        XCTAssertEqual(newest.pages.map(\.name), ["001.png"], "Only images are pages")
        XCTAssertEqual([newest.pages[0].width, newest.pages[0].height], [80, 30])

        let older = try await source.gallery(list.ids[1])
        XCTAssertEqual(older.title, "Work One")
        XCTAssertEqual(older.pages.map(\.name), ["1.png", "2.png", "10.png"])
        XCTAssertEqual(older.tags, ["Artist_A"], "The folders around a work are its tags")
        for id in list.ids { XCTAssertTrue(LocalFolders.isWorkID(id), "Folder works are numbered in their own band") }

        let page = try await source.image(older.pages[2], galleryID: older.id, thumbnail: false)
        XCTAssertEqual(UIImage(data: page)?.size, CGSize(width: 40, height: 60))
        let thumbnail = try await source.image(older.pages[0], galleryID: older.id, thumbnail: true)
        XCTAssertNotNil(UIImage(data: thumbnail))

        var search = GalleryQuery(text: "artist_a")
        search.typed = "artist_a"
        let found = try await source.list(search, offset: 0, count: 24)
        XCTAssertEqual(found.ids, [older.id], "A search matches folder names, underscores as spaces")
        search.typed = "work -two"
        let excluded = try await source.list(search, offset: 0, count: 24)
        XCTAssertEqual(excluded.ids, [older.id])

        // Connecting the same folder again keeps its numbers, so saved works open again.
        LocalFolders.remove(id: folder.id)
        let again = try connect(.comics)
        XCTAssertNotEqual(again.id, folder.id)
        let reread = try await XCTUnwrap(LocalFolderContent.for(again.siteKey)).list(GalleryQuery(), offset: 0, count: 24)
        XCTAssertEqual(reread.ids, list.ids)
    }

    func testANewFileShowsWhenTheListIsReadFromTheTop() async throws {
        try image("Work/1.png")
        let folder = try connect(.comics)
        let source = try XCTUnwrap(LocalFolderContent.for(folder.siteKey))
        let first = try await source.list(GalleryQuery(), offset: 0, count: 24)
        try image("Another/1.png")
        let refreshed = try await source.list(GalleryQuery(), offset: 0, count: 24)
        XCTAssertEqual(first.ids.count, 1)
        XCTAssertEqual(refreshed.ids.count, 2)
    }

    func testFolderWorksAndWebsiteWorksNeverAnswerForEachOther() async throws {
        let localID = LocalFolders.workIDs.lowerBound + 7
        let website = NamedSource(works: [localID: "website's", 5: "five"])
        let folder = NamedSource(works: [localID: "mine", 5: "not mine"])
        let key = "0000abcd" + LocalFolders.siteSuffix
        let content = SiteFallbackContent(primary: website, sourceFor: { $0 == key ? folder : website },
                                          sites: { ("a.example", ["a.example", key]) }, memory: WorkSiteMemory(file: nil))
        XCTAssertEqual(content.candidates(for: localID), [key])
        XCTAssertEqual(content.candidates(for: 5), ["a.example"])
        let mine = try await content.gallery(localID)
        XCTAssertEqual(mine.title, "mine")
        let five = try await content.gallery(5)
        XCTAssertEqual(five.title, "five")

        // A folder checked as the site lists its own works.
        let checked = SiteFallbackContent(primary: website, sourceFor: { $0 == key ? folder : website },
                                          sites: { (key, ["a.example", key]) }, memory: WorkSiteMemory(file: nil))
        _ = try await checked.list(GalleryQuery(), offset: 0, count: 10)
        let listed = await folder.lists
        XCTAssertEqual(listed, 1)

        // A folder gone from the device leaves its works unopened rather than asking websites.
        let gone = SiteFallbackContent(primary: website, sourceFor: { _ in website }, sites: { ("a.example", ["a.example"]) }, memory: WorkSiteMemory(file: nil))
        do { _ = try await gone.gallery(localID); XCTFail("A folder's work is never read from a website") }
        catch { XCTAssertEqual(error as? ContentError, .galleryNotFound) }
        XCTAssertTrue(CoverFillGuard.skipped(among: ["a.example", key], blocks: { $0 == "a.example" }).isEmpty,
                      "A folder doesn't count as another website a fill could read instead")
    }

    func testImageFoldersBrowseFolderByFolderAndSearchEveryFolder() async throws {
        try image("cat.png", age: 50)
        try image("dog.png", age: 10)
        try image("Trips/Seoul/tower.png")
        try image("Trips/beach.png")
        let folder = try connect(.images)
        let server = BooruServer(name: folder.name, baseURL: folder.serverURL, engine: .gelbooru)
        XCTAssertTrue(server.isLocalFolder)

        let top = try await BooruClient.shared.posts(server: server, query: "", page: 0)
        XCTAssertEqual(top.posts.map { $0.fileURL?.lastPathComponent }, ["dog.png", "cat.png"], "The folder's own images, newest first")
        XCTAssertEqual(top.posts.first.map { [$0.width, $0.height] }, [40, 60])

        let folders = try await LocalFolderImages.shared.folders(server: server, in: "")
        XCTAssertEqual(folders.map(\.name), ["Trips"])
        XCTAssertEqual([folders[0].images, folders[0].folders], [1, 1])
        XCTAssertNotNil(folders[0].cover)
        let inside = try await BooruClient.shared.poolPosts(server: server, poolID: folders[0].id, page: 0)
        XCTAssertEqual(inside.posts.map { $0.fileURL?.lastPathComponent }, ["beach.png"])
        XCTAssertEqual(inside.posts.first?.tags, ["trips"], "Its folders are an image's tags")

        let searched = try await BooruClient.shared.posts(server: server, query: "seoul order:score", page: 0)
        XCTAssertEqual(searched.posts.map { $0.fileURL?.lastPathComponent }, ["tower.png"])

        let address = try XCTUnwrap(searched.posts.first?.fileURL)
        XCTAssertEqual(address.host, folder.siteKey)
        XCTAssertEqual(LocalFolders.file(for: address)?.standardizedFileURL, root.appendingPathComponent("Trips/Seoul/tower.png").standardizedFileURL)
        let image = try await BooruViewerImageCache.shared.data(url: address, server: server)
        XCTAssertNotNil(UIImage(data: image))
        let escape = try XCTUnwrap(URL(string: "https://\(folder.siteKey)/Trips/../../secret.png"))
        XCTAssertNil(LocalFolders.file(for: escape), "An address never reaches outside its folder")
    }

    func testFolderWorksStayOffOtherDevices() throws {
        let manga = try AppDatabase.inMemory()
        _ = try manga.upsertWork(galleryId: 12345, title: "website work")
        _ = try manga.upsertWork(galleryId: LocalFolders.workIDs.lowerBound + 1, title: "folder work", site: "0000abcd" + LocalFolders.siteSuffix)
        let booru = try BooruStore()
        let folderServer = BooruServer(name: "Pictures", baseURL: URL(string: "https://0000abcd" + LocalFolders.siteSuffix)!, engine: .gelbooru)
        try booru.saveServer(folderServer)
        let suite = "local-folder-sync-" + UUID().uuidString
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let adapter = LibrarySyncAdapter(manga: manga, booru: booru, mangaDefaults: UserDefaults(suiteName: suite)!, booruDefaults: UserDefaults(suiteName: suite)!)
        let rows = try adapter.snapshot().values
        let works = rows.filter { $0.table == "manga.works" }.compactMap { $0.values["gallery_id"]?.integer }
        XCTAssertEqual(works, [12345])
        XCTAssertFalse(rows.contains { $0.table == "booru.servers" && $0.values["payload"]?.data.map { String(decoding: $0, as: UTF8.self).contains(LocalFolders.siteSuffix) } == true })
        XCTAssertFalse(rows.contains { $0.values["server_id"]?.string == folderServer.id || $0.values["server_id"]?.string == folderServer.canonicalAddress })
    }
}

private actor NamedSource: ContentProviding {
    let works: [Int64: String]
    private(set) var lists = 0
    init(works: [Int64: String]) { self.works = works }
    func gallery(_ id: Int64) async throws -> NativeGallery {
        guard let title = works[id] else { throw ContentError.galleryNotFound }
        return NativeGallery(id: id, title: title, artists: [], language: "", type: "", tags: [], pages: [])
    }
    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch {
        lists += 1
        return GalleryBatch(ids: Array(works.keys), hasMore: false)
    }
    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data { Data() }
    func suggestions(for token: String) async throws -> [TagSuggestion] { [] }
    nonisolated func cachedGallery(_ id: Int64) -> NativeGallery? { nil }
    nonisolated func cachedPreview(_ id: Int64) -> NativeGallery? { nil }
}
