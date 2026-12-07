import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A folder on this device the person connected like a website: comics mode reads each folder of
/// images inside it as one work, image mode browses it folder by folder. The files stay where
/// they are; only a security-scoped bookmark is kept, in this device's settings, never synced.
struct LocalFolder: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case comics, images }
    /// Eight hex digits, also the first label of the folder's site key.
    var id: String
    var name: String
    var kind: Kind
    var bookmark: Data
    /// The folder's name when it was connected. Work and image numbers come from it and the path
    /// inside, so connecting the same folder again opens what was saved from it.
    var seed: String

    /// The key comics mode lists the folder under, shaped like a host so links and site lists
    /// treat it as one connected site.
    var siteKey: String { id + LocalFolders.siteSuffix }
    /// The address image mode keeps for the folder's server. Never contacted.
    var serverURL: URL { URL(string: "https://" + siteKey)! }
}

/// The connected folders, and what they hold.
enum LocalFolders {
    static let siteSuffix = ".tegnal-folder"
    private static let key = "local.folders"
    private static let lock = NSLock()
    private nonisolated(unsafe) static var opened: [String: URL] = [:]
    private nonisolated(unsafe) static var cachedAll: [LocalFolder]?

    /// Works read from folders are numbered in a band no website uses, so a saved work's number
    /// alone says it came from a folder (works are saved by number across sites). The band stays
    /// inside what links accept.
    static let workIDs: ClosedRange<Int64> = 9_000_000_000...9_999_999_999
    static func isWorkID(_ id: Int64) -> Bool { workIDs.contains(id) }
    static func isSite(_ site: String?) -> Bool { site?.lowercased().hasSuffix(siteSuffix) == true }
    static func isServer(_ url: URL) -> Bool { isSite(url.host) }

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff"]
    static func isImage(_ url: URL) -> Bool { imageExtensions.contains(url.pathExtension.lowercased()) }

    private static var defaults: UserDefaults { ContentPreferences.defaults }

    static var all: [LocalFolder] {
        lock.withLock {
            if let cachedAll { return cachedAll }
            let decoded = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([LocalFolder].self, from: $0) } ?? []
            cachedAll = decoded
            return decoded
        }
    }

    static func folder(id: String) -> LocalFolder? { all.first { $0.id == id } }
    static func folder(site: String?) -> LocalFolder? {
        guard let site = site?.lowercased(), isSite(site) else { return nil }
        return folder(id: String(site.dropLast(siteSuffix.count)))
    }
    static func folder(server: BooruServer) -> LocalFolder? { folder(site: server.baseURL.host) }

    /// A folder's name for lists, or the key unchanged for a website.
    static func displayName(forSite site: String) -> String { folder(site: site)?.name ?? site }

    private static func save(_ folders: [LocalFolder]) {
        lock.withLock {
            cachedAll = folders
            defaults.set(try? JSONEncoder().encode(folders), forKey: key)
        }
    }

    enum AddError: LocalizedError {
        case unreadable
        var errorDescription: String? { L10n.text("This folder can’t be opened. Pick a folder on this device or in iCloud Drive.") }
    }

    /// Keeps access to a folder picked in the document picker. A folder already connected for the
    /// same mode is returned as it is.
    @discardableResult
    static func add(_ url: URL, kind: LocalFolder.Kind) throws -> LocalFolder {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil else { throw AddError.unreadable }
        if let known = all.first(where: { $0.kind == kind && resolve($0)?.standardizedFileURL == url.standardizedFileURL }) { return known }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        var id: String
        repeat { id = String(format: "%08x", UInt32.random(in: .min ... .max)) } while folder(id: id) != nil
        // The name the Files app shows ("On My iPhone"), not the folder's name on disk.
        let name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
        let folder = LocalFolder(id: id, name: name, kind: kind, bookmark: bookmark, seed: url.lastPathComponent)
        save(all + [folder])
        return folder
    }

    static func remove(id: String) {
        let url = lock.withLock { opened.removeValue(forKey: id) }
        url?.stopAccessingSecurityScopedResource()
        save(all.filter { $0.id != id })
        LocalFolderIndex.shared.forget(id)
    }

    static func rename(id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        save(all.map { folder in
            guard folder.id == id else { return folder }
            var renamed = folder
            renamed.name = trimmed
            return renamed
        })
    }

    /// The folder's place on this device, kept open while the app runs (the reader and lists read
    /// it at any time). Nil when the folder was moved away or deleted.
    static func resolve(_ folder: LocalFolder) -> URL? {
        if let url = lock.withLock({ opened[folder.id] }) { return url }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, bookmarkDataIsStale: &stale) else { return nil }
        _ = url.startAccessingSecurityScopedResource()
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            save(all.map { known in
                guard known.id == folder.id else { return known }
                var refreshed = known
                refreshed.bookmark = fresh
                return refreshed
            })
        }
        lock.withLock { opened[folder.id] = url }
        return url
    }

    /// A stable number for a path inside a folder: FNV-1a over the folder's seed and the path.
    static func hash(_ folder: String, _ path: String) -> UInt64 {
        var value: UInt64 = 0xcbf29ce484222325
        for byte in (folder + "\n" + path).utf8 { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
        return value
    }

    static func workID(folder: String, path: String) -> Int64 {
        workIDs.lowerBound + Int64(hash(folder, path) % UInt64(workIDs.count))
    }

    /// Image numbers only need to stay positive and stable.
    static func postID(folder: String, path: String) -> Int64 {
        1 + Int64(hash(folder, path) % (UInt64(1) << 52))
    }

    /// Files are named "1.jpg", "2.jpg" … "10.jpg": ordered as Finder orders them.
    static func naturalOrder(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }

    /// The pixel size from the file's header, without decoding it.
    static func pixelSize(_ url: URL) -> (Int, Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return (0, 0) }
        var width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation >= 5 { swap(&width, &height) }
        return (width, height)
    }

    /// A small JPEG of an image for cards and covers, its orientation applied.
    static func thumbnail(_ url: URL, maxPixel: Int = 480) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
              ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// One comic read from a folder: a folder that holds images directly.
struct LocalComic: Sendable {
    let id: Int64
    /// The folder's path inside the connected folder, "" for the connected folder itself.
    let path: String
    let title: String
    /// The folders between the connected folder and this one, outermost first.
    let parents: [String]
    let files: [String]
    let modified: Date
}

/// What a connected folder holds, read once and kept until it is refreshed.
final class LocalFolderIndex: @unchecked Sendable {
    static let shared = LocalFolderIndex()
    private let lock = NSLock()
    private var comics: [String: (read: Date, works: [LocalComic], byID: [Int64: LocalComic])] = [:]
    /// How deep comics are looked for, so a folder linked into itself can't run on.
    static let maximumDepth = 8

    func forget(_ folderID: String) { _ = lock.withLock { comics.removeValue(forKey: folderID) } }

    /// The folder's comics, newest first. `refresh` reads the folder again.
    func comics(in folder: LocalFolder, refresh: Bool = false) throws -> [LocalComic] {
        if !refresh, let cached = lock.withLock({ comics[folder.id] }) { return cached.works }
        guard let root = LocalFolders.resolve(folder) else { throw ContentError.galleryNotFound }
        let works = scanComics(root: root, seed: folder.seed)
        lock.withLock { comics[folder.id] = (Date(), works, Dictionary(works.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })) }
        return works
    }

    func comic(_ id: Int64, in folder: LocalFolder) throws -> LocalComic? {
        if let found = lock.withLock({ comics[folder.id]?.byID[id] }) { return found }
        if lock.withLock({ comics[folder.id] }) != nil { return nil }
        return try comics(in: folder).first { $0.id == id }
    }

    private func scanComics(root: URL, seed: String) -> [LocalComic] {
        let manager = FileManager.default
        var works: [LocalComic] = []
        func visit(_ url: URL, path: [String]) {
            guard path.count <= Self.maximumDepth,
                  let items = try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
            var images: [URL] = [], folders: [URL] = []
            for item in items {
                if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { folders.append(item) }
                else if LocalFolders.isImage(item) { images.append(item) }
            }
            if !images.isEmpty {
                let relative = path.joined(separator: "/")
                let newest = images.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max() ?? .distantPast
                works.append(LocalComic(id: LocalFolders.workID(folder: seed, path: relative), path: relative,
                                        title: path.last ?? url.lastPathComponent, parents: Array(path.dropLast()),
                                        files: images.map(\.lastPathComponent).sorted(by: LocalFolders.naturalOrder), modified: newest))
            }
            for child in folders.sorted(by: { LocalFolders.naturalOrder($0.lastPathComponent, $1.lastPathComponent) }) {
                visit(child, path: path + [child.lastPathComponent])
            }
        }
        visit(root, path: [])
        return works.sorted { $0.modified != $1.modified ? $0.modified > $1.modified : LocalFolders.naturalOrder($0.title, $1.title) }
    }
}

/// A connected folder read as a comics site: each folder of images is a work, its images are the
/// pages in name order. Lists are newest first; a search matches the title and folder names.
final class LocalFolderContent: ContentProviding, Sendable {
    let folderID: String
    private let index: LocalFolderIndex

    init(folderID: String, index: LocalFolderIndex = .shared) {
        self.folderID = folderID
        self.index = index
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var sources: [String: LocalFolderContent] = [:]
    static func `for`(_ site: String) -> LocalFolderContent? {
        guard let folder = LocalFolders.folder(site: site) else { return nil }
        return lock.withLock {
            if let source = sources[folder.id] { return source }
            let source = LocalFolderContent(folderID: folder.id)
            sources[folder.id] = source
            return source
        }
    }

    private func folder() throws -> LocalFolder {
        guard let folder = LocalFolders.folder(id: folderID) else { throw ContentError.galleryNotFound }
        return folder
    }

    private func root() throws -> URL {
        guard let url = LocalFolders.resolve(try folder()) else { throw ContentError.galleryNotFound }
        return url
    }

    private func directory(of comic: LocalComic) throws -> URL {
        comic.path.isEmpty ? try root() : try root().appendingPathComponent(comic.path, isDirectory: true)
    }

    private func nativeGallery(_ comic: LocalComic, sized: Bool) throws -> NativeGallery {
        let directory = try directory(of: comic)
        let stamp = Int(comic.modified.timeIntervalSince1970)
        let pages = comic.files.enumerated().map { index, name in
            let (width, height) = sized ? LocalFolders.pixelSize(directory.appendingPathComponent(name)) : (0, 0)
            return GalleryPage(hash: "local:\(folderID):\(comic.id):\(stamp):\(name)", name: name, width: width, height: height,
                               hasAVIF: false, index: index + 1)
        }
        let tags = comic.parents.map { $0.replacingOccurrences(of: " ", with: "_") }
        return NativeGallery(id: comic.id, title: comic.title, artists: [], language: "", type: "", tags: tags,
                             pages: pages, pageCount: pages.count)
    }

    private func comic(_ id: Int64) throws -> LocalComic {
        guard LocalFolders.isWorkID(id), let comic = try index.comic(id, in: try folder()) else { throw ContentError.galleryNotFound }
        return comic
    }

    func gallery(_ id: Int64) async throws -> NativeGallery {
        let comic = try comic(id)
        return try await Task.detached(priority: .userInitiated) { try self.nativeGallery(comic, sized: true) }.value
    }

    func preview(_ id: Int64) async throws -> NativeGallery { try nativeGallery(try comic(id), sized: false) }
    func cachedGallery(_ id: Int64) -> NativeGallery? { nil }
    func cachedPreview(_ id: Int64) -> NativeGallery? { (try? comic(id)).flatMap { try? nativeGallery($0, sized: false) } }

    func list(_ query: GalleryQuery, offset: Int, count: Int) async throws -> GalleryBatch {
        let folder = try folder(), index = index
        // A list read from the top reads the folder again, so new files show on refresh.
        let works = try await Task.detached(priority: .userInitiated) { try index.comics(in: folder, refresh: offset == 0) }.value
        let terms = Self.terms(query.typed ?? query.text)
        let matching = terms.isEmpty ? works : works.filter { comic in
            let text = ([comic.title] + comic.parents).joined(separator: " ").replacingOccurrences(of: "_", with: " ")
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return terms.allSatisfy { $0.excluded != text.contains($0.word) }
        }
        let sorted = query.sort == .latest ? matching : matching.sorted { LocalFolders.naturalOrder($0.title, $1.title) }
        let page = sorted.dropFirst(offset).prefix(count)
        return GalleryBatch(ids: page.map(\.id), hasMore: offset + page.count < sorted.count, total: sorted.count)
    }

    static func terms(_ text: String) -> [(word: String, excluded: Bool)] {
        text.split(whereSeparator: \.isWhitespace).compactMap { raw in
            let excluded = raw.hasPrefix("-")
            let word = String(excluded ? raw.dropFirst() : raw[...]).replacingOccurrences(of: "_", with: " ")
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return word.isEmpty ? nil : (word, excluded)
        }
    }

    func image(_ page: GalleryPage, galleryID: Int64, thumbnail: Bool) async throws -> Data {
        let comic = try comic(galleryID)
        let file = try directory(of: comic).appendingPathComponent(page.name)
        return try await Task.detached(priority: thumbnail ? .utility : .userInitiated) {
            try Task.checkCancellation()
            if thumbnail, let small = LocalFolders.thumbnail(file) { return small }
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { throw ContentError.galleryNotFound }
            return data
        }.value
    }

    func suggestions(for token: String) async throws -> [TagSuggestion] { [] }
}
