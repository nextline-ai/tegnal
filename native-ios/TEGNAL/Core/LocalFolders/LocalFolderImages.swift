import Foundation

extension BooruServer {
    /// A folder on this device connected to image mode, read by `LocalFolderImages`, never contacted.
    var isLocalFolder: Bool { LocalFolders.isServer(baseURL) }
}

extension LocalFolders {
    /// The address an image in a connected folder is kept under: the folder's key as host and the
    /// path inside it. Saved images keep it, so they open again wherever the folder now is.
    static func address(site: String, path: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = site
        parts.path = "/" + path
        return parts.url
    }

    /// The file an image address names, inside its connected folder, or nil for any other address.
    static func file(for url: URL) -> URL? {
        guard let folder = folder(site: url.host), let root = resolve(folder) else { return nil }
        let relative = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !relative.split(separator: "/").contains("..") else { return nil }
        return relative.isEmpty ? root : root.appendingPathComponent(relative)
    }
}

/// A folder inside a connected image folder, as a tile to step into.
struct LocalImageFolder: Identifiable, Hashable, Sendable {
    /// Also the pool number its list is opened with.
    let id: Int64
    let name: String
    let path: String
    /// Images directly inside, and folders inside.
    let images: Int
    let folders: Int
    /// The first image found inside, for the tile.
    let cover: URL?
}

/// A connected folder read as an image server: each folder's images newest first, the folders
/// inside it as tiles (pools), and a search that looks through every folder for the words in
/// folder and file names.
actor LocalFolderImages: BooruProviding {
    static let shared = LocalFolderImages()
    static let pageSize = 40

    /// Folder lists are opened as pools; their numbers name paths read this session.
    private var paths: [Int64: (site: String, path: String)] = [:]

    private struct Entry { let path: String; let name: String; let modified: Date }

    private func root(_ server: BooruServer) throws -> (LocalFolder, URL) {
        guard let folder = LocalFolders.folder(server: server), let url = LocalFolders.resolve(folder) else { throw BooruError.invalidResponse }
        return (folder, url)
    }

    private nonisolated func listing(_ directory: URL) -> (images: [URL], folders: [URL]) {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                                                   options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
        var images: [URL] = [], folders: [URL] = []
        for item in items {
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { folders.append(item) }
            else if LocalFolders.isImage(item) { images.append(item) }
        }
        return (images, folders.sorted { LocalFolders.naturalOrder($0.lastPathComponent, $1.lastPathComponent) })
    }

    private nonisolated func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// The image as a post: its folders are its tags, so tag taps and searches find its neighbours.
    nonisolated func post(_ file: URL, path: String, folder: LocalFolder, server: BooruServer) -> BooruPost? {
        guard let address = LocalFolders.address(site: folder.siteKey, path: path) else { return nil }
        let (width, height) = LocalFolders.pixelSize(file)
        let tags = path.split(separator: "/").dropLast().map { $0.replacingOccurrences(of: " ", with: "_").lowercased() }
        return BooruPost(serverID: server.id, postID: LocalFolders.postID(folder: folder.seed, path: path),
                         previewURL: address, sampleURL: address, fileURL: address, width: width, height: height,
                         tags: tags, artists: [], rating: "g", score: 0, fileExtension: file.pathExtension.lowercased())
    }

    private func page(_ files: [(URL, String)], page: Int, folder: LocalFolder, server: BooruServer) -> BooruBatch {
        let slice = files.dropFirst(page * Self.pageSize).prefix(Self.pageSize)
        let posts = slice.compactMap { post($0.0, path: $0.1, folder: folder, server: server) }
        return BooruBatch(posts: posts, hasMore: (page + 1) * Self.pageSize < files.count)
    }

    /// Images directly in a folder, newest first.
    private func images(in path: String, server: BooruServer, page number: Int) throws -> BooruBatch {
        let (folder, root) = try root(server)
        let directory = path.isEmpty ? root : root.appendingPathComponent(path, isDirectory: true)
        let files = listing(directory).images.map { ($0, modified($0)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : LocalFolders.naturalOrder($0.0.lastPathComponent, $1.0.lastPathComponent) }
            .map { ($0.0, path.isEmpty ? $0.0.lastPathComponent : path + "/" + $0.0.lastPathComponent) }
        return page(files, page: number, folder: folder, server: server)
    }

    func posts(server: BooruServer, query: String, page number: Int) async throws -> BooruBatch {
        // Words a website would read as orders or ratings mean nothing here.
        let words = LocalFolderContent.terms(query.split(whereSeparator: \.isWhitespace)
            .filter { !$0.contains(":") }.joined(separator: " "))
        guard !words.isEmpty else { return try images(in: "", server: server, page: number) }
        let (folder, root) = try root(server)
        var found: [(URL, String, Date)] = []
        func visit(_ directory: URL, path: [String]) {
            guard path.count <= LocalFolderIndex.maximumDepth else { return }
            let (images, folders) = listing(directory)
            for image in images {
                let relative = (path + [image.lastPathComponent]).joined(separator: "/")
                let text = relative.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "/", with: " ")
                    .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                if words.allSatisfy({ $0.excluded != text.contains($0.word) }) { found.append((image, relative, modified(image))) }
            }
            for child in folders { visit(child, path: path + [child.lastPathComponent]) }
        }
        visit(root, path: [])
        let files = found.sorted { $0.2 > $1.2 }.map { ($0.0, $0.1) }
        return page(files, page: number, folder: folder, server: server)
    }

    /// The folders inside `path`, for tiles above its images.
    func folders(server: BooruServer, in path: String) throws -> [LocalImageFolder] {
        let (folder, root) = try root(server)
        let directory = path.isEmpty ? root : root.appendingPathComponent(path, isDirectory: true)
        return listing(directory).folders.map { child in
            let inner = path.isEmpty ? child.lastPathComponent : path + "/" + child.lastPathComponent
            let (images, folders) = listing(child)
            let cover = coverImage(child, depth: 0).flatMap { file -> URL? in
                let relative = String(file.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return LocalFolders.address(site: folder.siteKey, path: relative)
            }
            return register(LocalImageFolder(id: poolID(server: server, path: inner), name: child.lastPathComponent, path: inner,
                                             images: images.count, folders: folders.count, cover: cover), site: folder.siteKey)
        }
    }

    private nonisolated func coverImage(_ directory: URL, depth: Int) -> URL? {
        let (images, folders) = listing(directory)
        if let first = images.min(by: { LocalFolders.naturalOrder($0.lastPathComponent, $1.lastPathComponent) }) { return first }
        guard depth < 3 else { return nil }
        for child in folders { if let found = coverImage(child, depth: depth + 1) { return found } }
        return nil
    }

    private func poolID(server: BooruServer, path: String) -> Int64 {
        LocalFolders.postID(folder: (LocalFolders.folder(server: server)?.seed ?? "") + "\u{1}", path: path)
    }

    private func register(_ folder: LocalImageFolder, site: String) -> LocalImageFolder {
        paths[folder.id] = (site, folder.path)
        return folder
    }

    /// The path a folder list was opened for.
    func path(ofPool id: Int64) -> String? { paths[id]?.path }

    func pools(server: BooruServer, query: String, page: Int) async throws -> [BooruPool] {
        guard page == 0 else { return [] }
        let words = LocalFolderContent.terms(query)
        let (_, root) = try root(server)
        var result: [BooruPool] = []
        func visit(_ directory: URL, path: [String]) {
            guard path.count <= LocalFolderIndex.maximumDepth else { return }
            let (images, folders) = listing(directory)
            if !path.isEmpty, !images.isEmpty {
                let relative = path.joined(separator: "/")
                let text = relative.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                if words.allSatisfy({ $0.excluded != text.contains($0.word) }) {
                    let id = poolID(server: server, path: relative)
                    paths[id] = (server.baseURL.host ?? "", relative)
                    result.append(BooruPool(id: id, name: relative, count: images.count, hasKnownCount: true))
                }
            }
            for child in folders { visit(child, path: path + [child.lastPathComponent]) }
        }
        visit(root, path: [])
        return result
    }

    func poolPosts(server: BooruServer, poolID: Int64, page: Int) async throws -> BooruBatch {
        guard let path = paths[poolID]?.path else { return BooruBatch(posts: [], hasMore: false) }
        return try images(in: path, server: server, page: page)
    }

    func suggestions(server: BooruServer, token: String) async throws -> [BooruTag] { [] }
    func notes(server: BooruServer, postID: Int64) async throws -> [BooruNote] { [] }
    func details(server: BooruServer, post: BooruPost) async throws -> BooruPost { post }
    func tags(server: BooruServer, names: [String]) async throws -> [BooruTag] { [] }
    func wiki(server: BooruServer, tag: String) async throws -> StudyWiki? { nil }
    func relatedTags(server: BooruServer, tag: String) async throws -> [StudyRelatedTag] { [] }
}
