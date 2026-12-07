import SwiftUI
import UniformTypeIdentifiers

/// Connects a folder on this device as a site of comics or image mode: the document picker, then
/// the folder joins the library's sites and is checked.
struct ConnectFolderButton<Label: View>: View {
    let kind: LocalFolder.Kind
    var identifier = "folder.connect"
    @ViewBuilder var label: () -> Label
    @Environment(AppEnvironment.self) private var env
    @Environment(BooruStore.self) private var store
    @State private var choosing = false
    @State private var failure: String?

    var body: some View {
        Button { choosing = true } label: { label() }
            .accessibilityIdentifier(identifier)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                guard case .success(let url) = result else { return }
                do {
                    switch kind {
                    case .comics: try env.connectComicsFolder(url)
                    case .images: try store.connectFolder(url)
                    }
                } catch { failure = error.localizedDescription }
            }
            .alert(L10n.text("Couldn’t Connect the Folder"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button(L10n.text("OK"), role: .cancel) {}
            } message: { Text(failure ?? "") }
    }
}

extension ConnectFolderButton where Label == SwiftUI.Label<Text, Image> {
    init(kind: LocalFolder.Kind, identifier: String = "folder.connect") {
        self.init(kind: kind, identifier: identifier) { SwiftUI.Label(L10n.text("Connect a Folder"), systemImage: "folder.badge.plus") }
    }
}

/// What a connected folder offers in place of a website's settings: its name, where it is,
/// reading it again and removing it. Removing leaves the files where they are.
struct LocalFolderSettingsView: View {
    let folderID: String
    let remove: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var path: String?
    @State private var works: Int?
    @State private var confirmingRemoval = false

    var body: some View {
        List {
            if LocalFolders.folder(id: folderID)?.kind != .images { Section(L10n.text("Name")) {
                TextField(L10n.text("Name"), text: $name)
                    .onSubmit { LocalFolders.rename(id: folderID, to: name) }
                    .accessibilityIdentifier("folder.settings.name")
            } }
            Section {
                LabeledContent(L10n.text("Location"), value: path ?? L10n.text("Can’t be found"))
                if let works { LabeledContent(L10n.text("Works"), value: String(works)) }
                Button(L10n.text("Read Folder Again"), systemImage: "arrow.clockwise") { Task { await read(refresh: true) } }
                    .accessibilityIdentifier("folder.settings.refresh")
            } footer: {
                Text(L10n.text("The files stay in this folder; TEGNAL only reads them. Lists read the folder again when you pull to refresh. What you save from a folder stays on this device: it isn’t synced to your other devices."))
            }
            Section {
                Button(L10n.text("Remove Folder"), role: .destructive) { confirmingRemoval = true }
                    .accessibilityIdentifier("folder.settings.remove")
            }
        }
        .navigationTitle(name.isEmpty ? L10n.text("Folder") : name).navigationBarTitleDisplayMode(.inline)
        .onDisappear { LocalFolders.rename(id: folderID, to: name) }
        .task { await read(refresh: false) }
        .confirmationDialog(L10n.text("Remove this folder from TEGNAL?"), isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button(L10n.text("Remove Folder"), role: .destructive) { remove(); dismiss() }
        } message: {
            Text(LocalFolders.folder(id: folderID)?.kind == .images
                 ? L10n.text("The files in the folder are not deleted. Images you saved from it leave Saved.")
                 : L10n.text("The files in the folder are not deleted. Works you saved from it stay in Saved but can’t open until you connect the folder again."))
        }
    }

    private func read(refresh: Bool) async {
        guard let folder = LocalFolders.folder(id: folderID) else { return }
        if name.isEmpty { name = folder.name }
        path = LocalFolders.resolve(folder)?.path(percentEncoded: false)
        guard folder.kind == .comics else { return }
        works = await Task.detached { try? LocalFolderIndex.shared.comics(in: folder, refresh: refresh).count }.value
    }
}

/// The folders inside an image folder, as a row of tiles above its images; a tile opens that
/// folder the same way, its own folders on top.
struct LocalFolderTiles: View {
    let server: BooruServer
    /// The folder list this row sits in, nil for the connected folder itself.
    let pool: BooruPool?
    let source: any BooruProviding
    /// Changes when the list is read again, so the row follows.
    var revision = 0
    @Environment(\.booruBrowsingMode) private var browsingMode
    @State private var folders: [LocalImageFolder] = []

    var body: some View {
        // A real container even while empty, so the task below runs and fills it.
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if !folders.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if pool == nil {
                        Label(LocalFolders.folder(server: server)?.name ?? server.displayName, systemImage: "folder")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 16)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 10) {
                            ForEach(folders) { folder in
                                NavigationLink {
                                    BooruFeedView(server: server, source: source,
                                                  pool: BooruPool(id: folder.id, name: folder.name, count: folder.images, hasKnownCount: true))
                                        .environment(\.booruBrowsingMode, browsingMode)
                                } label: { tile(folder) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("folder.tile.\(folder.name)")
                            }
                        }.padding(.horizontal, 16)
                    }
                }
            }
        }
        .task(id: "\(pool?.id ?? 0)|\(revision)") {
            let path = pool == nil ? "" : await LocalFolderImages.shared.path(ofPool: pool!.id)
            guard let path else { return }
            folders = (try? await LocalFolderImages.shared.folders(server: server, in: path)) ?? []
            Shown.shared.set(folders.count, server: server, pool: pool)
        }
    }

    private func tile(_ folder: LocalImageFolder) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                Color(uiColor: .tertiarySystemFill)
                if let cover = folder.cover {
                    BooruThumbnail(post: BooruPost(serverID: server.id, postID: 0, previewURL: cover, sampleURL: cover, fileURL: cover,
                                                   width: 0, height: 0, tags: [], artists: [], rating: "g", score: 0,
                                                   fileExtension: cover.pathExtension.lowercased()), server: server)
                } else {
                    Image(systemName: "folder.fill").font(.largeTitle).foregroundStyle(.tint)
                }
            }
            .frame(width: 112, height: 112).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "folder.fill").font(.caption).foregroundStyle(.white).padding(6)
                    .background(.black.opacity(0.45), in: Circle()).padding(6)
            }
            Text(folder.name).font(.footnote.weight(.medium)).lineLimit(1).frame(width: 112, alignment: .leading)
            Text(Self.summary(folder)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// How many folder tiles each list shows, so the list leaves out "No Posts" under them. Observed,
    /// because the list's scroll view redraws for what it observes rather than for its own state.
    @MainActor @Observable final class Shown {
        static let shared = Shown()
        private var counts: [String: Int] = [:]
        private static func key(_ server: BooruServer, _ pool: BooruPool?) -> String { "\(server.id)|\(pool?.id ?? 0)" }
        func count(server: BooruServer, pool: BooruPool?) -> Int { counts[Self.key(server, pool)] ?? 0 }
        func set(_ count: Int, server: BooruServer, pool: BooruPool?) {
            if counts[Self.key(server, pool)] != count { counts[Self.key(server, pool)] = count }
        }
    }

    static func summary(_ folder: LocalImageFolder) -> String {
        switch (folder.images, folder.folders) {
        case (let images, 0): return L10n.text("%@ images", String(images))
        case (0, let folders): return L10n.text("%@ folders", String(folders))
        case (let images, let folders): return L10n.text("%@ images · %@ folders", String(images), String(folders))
        }
    }
}
