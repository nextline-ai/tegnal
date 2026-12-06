import SwiftUI

/// A video as a row: picture on the left, words on the right. Used wherever many are listed tightly.
struct VideoRow: View {
    let item: VideoItem
    var subtitle: String?
    var playing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var store: VideoStore { .shared }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Color.black
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { VideoThumbnail(item: item) }
                .overlay(alignment: .bottomTrailing) {
                    if item.duration > 0 { VideoBadge(text: VideoFormat.duration(item.duration)).padding(5) }
                }
                .overlay(alignment: .topLeading) { if VideoDownloads.shared.isDownloaded(item) { VideoDownloadedBadge(inset: 5) } }
                .overlay {
                    if playing {
                        Color.black.opacity(0.5)
                        // Over the darkened picture the bright orange reads best. It stands still with motion reduced.
                        Image(systemName: "waveform").font(.title3.weight(.bold)).foregroundStyle(VideoStyle.accent)
                            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                    }
                }
                .overlay(alignment: .bottom) { VideoWatchedBar(watch: store.watch(for: item)) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(width: 150)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.subheadline.weight(.medium)).foregroundStyle(playing ? VideoStyle.accentText : .primary)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Text(subtitle ?? VideoText.byline(item)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct VideoSavedSearch: Identifiable, Hashable {
    let query: String
    var id: String { query }
}

/// Saved in video mode, laid out as the other libraries lay theirs out: a search of everything
/// saved, then the folders as cards, with what was watched lately as the first of them. Videos left
/// part-way sit above the folders, since carrying on with one is what a person most often comes for.
struct VideoSavedView: View {
    @State private var creating = false
    @State private var newName = ""
    @State private var renaming: VideoFolder?
    @State private var showRename = false
    @State private var renameDraft = ""
    @State private var recoloring: VideoFolder?
    @State private var deleting: VideoFolder?
    @State private var reordering = false
    @State private var searchText = ""
    @State private var searchResults: VideoSavedSearch?
    @FocusState private var searchFocused: Bool
    @State private var width: CGFloat = 390
    @Environment(AppEnvironment.self) private var env
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @SwiftUI.AppStorage("video.showsRecentInSaved", store: ContentPreferences.defaults) private var showsRecent = true
    private var store: VideoStore { .shared }
    private var folders: [VideoFolder] { VideoDownloadsFolder.shownFolders() }

    var body: some View {
        let geometry = ArtworkGridGeometry.folders(width: width, chosen: env.folderColumns(for: .video), regular: sizeClass == .regular,
                                                   accessibility: typeSize.isAccessibilitySize, removesPadding: env.removesGridPadding(for: .video))
        TuckedSearchScrollView(text: $searchText, focused: $searchFocused, prompt: L10n.text("Search saved videos"), identifier: "video.savedSearch", submit: {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty { searchResults = VideoSavedSearch(query: query) }
        }) {
            EmptyView()
        } content: {
            VStack(spacing: 0) {
                if !store.continuing.isEmpty {
                    // The strip's videos are as wide as the folder tiles under it.
                    VideoContinueCard(geometry: geometry)
                        .environment(\.artworkCellStyle, ArtworkCellStyle(width: geometry.cellWidth, removesPadding: env.removesGridPadding(for: .video), spacing: geometry.spacing))
                        .padding(.horizontal, geometry.margin).padding(.top, 8)
                }
                ArtworkGrid(mode: .video, kind: .folders) { _ in
                    if showsRecent {
                        NavigationLink(value: VideoRoute.history) {
                            VideoFolderCard(title: L10n.text("Recent Videos"), color: RecentFolderStyle.color, items: store.history.prefix(4).map(\.item), count: store.history.count)
                                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .contextMenu { Button(L10n.text("Hide from Saved"), systemImage: "eye.slash") { showsRecent = false } }
                        }
                        .buttonStyle(.plain).accessibilityIdentifier("video.recentFolder")
                    }
                    ForEach(folders) { folder in
                        // Downloads is a folder like the others, listing the downloads still coming too.
                        NavigationLink(value: folder.isDownloads ? VideoRoute.downloads : VideoRoute.folder(folder)) {
                            card(folder).contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .contextMenu { menu(for: folder) }
                        }
                        .buttonStyle(.plain).accessibilityIdentifier(folder.isDownloads ? "video.downloadsFolder" : "video.folder.\(folder.id)")
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if abs(width - $0) > 0.5 { width = $0 } }
        .scrollDismissesKeyboard(.interactively)
        // Reads the signed-in website's favorites and the iCloud library again now, as comics' Saved does.
        .refreshable { await VideoLibraryRefresh.shared.refresh(env: env) }
        .navigationDestination(item: $searchResults) { VideoFolderContentsView(kind: .search($0.query)) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                AppToolbarActions {
                    Button { creating = true } label: { Image(systemName: "folder.badge.plus").font(.system(size: 17, weight: .medium)) }
                        .accessibilityLabel(L10n.text("Create Folder")).accessibilityIdentifier("video.createFolder")
                    VideoSiteMenu(compact: true)
                }
            }
        }
        .background {
            FolderNameAlert(isPresented: $creating, name: $newName, identifier: "video.folderName") { store.addFolder($0) }.frame(width: 0, height: 0)
            FolderNameAlert(isPresented: $showRename, name: $renameDraft, identifier: "folder.rename", title: "Rename Folder", actionTitle: "Save") { value in
                if let renaming { store.rename(renaming, to: value) }
            }.frame(width: 0, height: 0)
        }
        .appSheet(isPresented: $reordering) { VideoFolderOrderView() }
        .appSheet(item: $recoloring) { folder in
            FolderColorSheet(title: folder.name, color: folder.color) { store.recolor(folder, to: $0) } preview: { color in
                card(folder.recolored(color))
            }
        }
        .confirmationDialog(L10n.text("Delete Folder?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button(L10n.text("Delete"), role: .destructive) { if let deleting { store.remove(deleting) }; deleting = nil }
        } message: { Text(L10n.text("Videos in this folder will move to Uncategorized.")) }
        .videoMiniClearance()
        .accessibilityIdentifier("video.library")
    }

    private func card(_ folder: VideoFolder) -> some View {
        let items = folder.isDownloads ? VideoDownloadsFolder.items() : store.saved(in: folder.id).map(\.item)
        // The mark shows only where it tells folders apart: with more than one website connected.
        return VideoFolderCard(title: folder.name, color: folder.color, items: Array(items.prefix(4)), count: items.count,
                               isGlobal: folder.isGlobal && !folder.isUnfiled && !folder.isDownloads && store.sites.count > 1)
    }

    @ViewBuilder private func menu(for folder: VideoFolder) -> some View {
        // Downloads keeps its name and color, and goes away by itself once empty, as comics' does.
        if !folder.isDownloads { Button(L10n.text("Change Color"), systemImage: "paintpalette") { recoloring = folder } }
        if store.folders.count > 1 { Button(L10n.text("Reorder Folders"), systemImage: "arrow.up.arrow.down") { reordering = true } }
        if !folder.isUnfiled && !folder.isDownloads {
            Button(L10n.text("Rename Folder"), systemImage: "pencil") { renaming = folder; renameDraft = folder.name; showRename = true }
            // As in image mode: a global folder shows whichever website is chosen.
            Toggle(isOn: Binding(get: { folder.isGlobal }, set: { store.setGlobal(folder, $0) })) { Label(L10n.text("Global Folder"), systemImage: "globe") }
                .accessibilityIdentifier("video.globalFolder")
            Button(L10n.text("Delete Folder"), systemImage: "trash", role: .destructive) { deleting = folder }
        }
    }
}

/// A folder of videos as the other libraries draw a folder: four pictures over its name and count, on its color.
struct VideoFolderCard: View {
    @Environment(\.artworkCellStyle) private var style
    let title: String
    let color: Int64
    let items: [VideoItem]
    let count: Int
    var isGlobal = false
    var body: some View {
        let text = FolderBentoFrame<EmptyView>.textColor(color)
        FolderBentoFrame(color: color, title: title, count: count, isGlobal: isGlobal) { index in
            text.opacity(0.12).frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if items.indices.contains(index) { VideoThumbnail(item: items[index]) }
                    else { Image(systemName: "play.rectangle").font(.system(size: style.fontSize(20))).foregroundStyle(text.opacity(0.3)) }
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: style.radius(FolderBentoMetrics.cellRadius), style: .continuous))
        }
    }
}

/// Videos left part-way, in a strip above the folders, drawn as Explore draws an artist's run of works.
/// Its videos are as wide as a folder tile, so the strip and the folders read as one grid.
private struct VideoContinueCard: View {
    /// The folder grid's geometry: the width of each video and the gap between them.
    let geometry: ArtworkGridGeometry
    private var store: VideoStore { .shared }
    var body: some View {
        let watches = Array(store.continuing.prefix(12))
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: VideoRoute.history) {
                HStack(spacing: 10) {
                    Image(systemName: "play.circle").font(.body.weight(.semibold)).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.text("Continue Watching")).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Text(L10n.text("%@ videos", String(store.continuing.count))).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 12)
            .accessibilityElement(children: .combine)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: max(8, geometry.spacing)) {
                    ForEach(watches) { watch in
                        VideoLibraryCell(item: watch.item, caption: L10n.text("%@ left", VideoFormat.duration(Int(max(0, watch.duration - watch.position)))), showsSaved: true) {
                            VideoItemMenu(item: watch.item, openUploader: { VideoRouter.shared.open($0) })
                            Button(role: .destructive) { store.forget(watch.item) } label: { Label(L10n.text("Remove from History"), systemImage: "clock.badge.xmark") }
                        }
                        .frame(width: geometry.folderTile.width)
                    }
                }.padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("video.continue")
    }
}

/// Saved's Downloads folder: downloaded videos saved nowhere else, after the downloads still coming
/// of videos saved nowhere (which land there once whole).
@MainActor enum VideoDownloadsFolder {
    static func coming(store: VideoStore = .shared, downloads: VideoDownloads = .shared) -> [VideoItem] {
        downloads.shown.filter { $0.state != .done && !store.isKept($0.item) }.map(\.item)
    }
    static func items(store: VideoStore = .shared, downloads: VideoDownloads = .shared) -> [VideoItem] {
        coming(store: store, downloads: downloads) + store.saved(in: VideoFolder.downloadsID).map(\.item)
    }
    /// Saved's folders, with Downloads after Uncategorized while it holds anything.
    static func shownFolders(store: VideoStore = .shared) -> [VideoFolder] {
        store.shownFolders(unfiledName: L10n.text("Uncategorized"), downloadsName: L10n.text("Downloads"), downloads: coming(store: store).count)
    }
}

/// A folder's videos, what was watched lately, or a search of everything saved: the same screen
/// the other libraries show for a folder, with its search field, Select and the grid.
struct VideoFolderContentsView: View {
    enum Kind: Hashable { case folder(VideoFolder), history, search(String), downloads }
    let kind: Kind
    /// One group of the folder, opened from its strip.
    var groupPage: MediaGroupPage? = nil
    @State private var arrangement = MediaArrangement()
    @State private var openedGroup: MediaGroupPage?
    @State private var arranged = MediaArrangedCache<Entry>()
    @State private var query = ""
    @State private var queryLoaded = false
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var confirmingDelete = false
    @FocusState private var searchFocused: Bool
    @State private var showGroups = false
    @State private var pendingGroupJump: AnyHashable?
    /// The columns the grid lays out, which a grouped folder's rows are cut by.
    @State private var gridColumns = GridColumnsMemo()
    private var store: VideoStore { .shared }

    private var isHistory: Bool { kind == .history }
    private var isDownloads: Bool { kind == .downloads }
    private var downloads: VideoDownloads { .shared }
    private var folder: VideoFolder? { if case .folder(let folder) = kind { return folder }; return nil }
    private struct Entry: Identifiable, Sendable {
        let item: VideoItem; let caption: String?
        /// When it was saved, for the fast scroller's label; nil outside a folder.
        var savedAt: Date? = nil
        var id: String { item.id }
    }
    /// A folder's videos, Downloads included, can be ordered and grouped; Recent Videos and search cannot.
    private var showsArrangement: Bool {
        guard groupPage == nil else { return false }
        switch kind { case .folder, .downloads: return true; case .history, .search: return false }
    }
    /// The folder the choice is kept for.
    private var arrangementFolder: String? {
        switch kind {
        case .folder(let folder): folder.id
        case .downloads: "downloads"
        case .history, .search: nil
        }
    }
    private var layout: (items: [Entry], lines: [MediaLine<Entry>]) {
        let base = listedEntries
        guard showsArrangement || groupPage != nil else { return (base, []) }
        return arranged.value(base, arrangement: arrangement, page: groupPage) { $0.item.arrangementFacts }
    }
    private var entries: [Entry] { layout.items }
    private var listedEntries: [Entry] {
        if isDownloads {
            let words = query.lowercased().split(whereSeparator: \.isWhitespace)
            return VideoDownloadsFolder.items().filter { item in
                let hay = ([item.title, item.uploader?.name ?? ""] + (item.tags ?? []) + (item.categories ?? [])).joined(separator: " ").lowercased()
                return words.allSatisfy { hay.contains($0) }
            }.map { Entry(item: $0, caption: VideoText.state(downloads.download(for: $0), progress: downloads.progress)) }
        }
        if isHistory {
            let words = query.lowercased().split(whereSeparator: \.isWhitespace)
            return store.history.filter { watch in
                let hay = (watch.item.title + " " + (watch.item.uploader?.name ?? "")).lowercased()
                return words.allSatisfy { hay.contains($0) }
            }.map { watch in
                Entry(item: watch.item, caption: [watch.watchedAt.formatted(.relative(presentation: .named).locale(Locale(identifier: L10n.language))), watch.item.uploader?.name]
                    .compactMap { $0 }.joined(separator: " · "))
            }
        }
        return store.saved(in: folder?.id, matching: query).map { Entry(item: $0.item, caption: nil, savedAt: $0.savedAt) }
    }
    private var title: String {
        switch kind {
        case .folder(let folder): groupPage?.title ?? store.folders.first { $0.id == folder.id }?.name ?? folder.name
        case .history: L10n.text("Recent Videos")
        case .downloads: groupPage?.title ?? L10n.text("Downloads")
        case .search: L10n.text("Saved")
        }
    }

    var body: some View {
        let layout = layout
        let entries = layout.items
        ScrollViewReader { proxy in
            SearchScrollView(text: $query, focused: $searchFocused, prompt: L10n.text(isHistory ? "Search videos" : "Search saved videos"), identifier: "video.folderSearch", topID: "video.folder.top",
                             fastScroll: fastScroll(layout)) {
            EmptyView()
        } controls: {
                HStack {
                    if showsArrangement {
                        ScrollView(.horizontal, showsIndicators: false) {
                            MediaArrangementMenus(library: .videos, arrangement: arrangement) { next in
                                arrangement = next
                                MediaArrangement.store(next, .videos, folder: arrangementFolder)
                            }
                        }
                    } else {
                        Spacer()
                    }
                    GridColumnsButton()
                }.padding(.horizontal, 16).padding(.bottom, 8)
            } content: {
                    Group {
                        if entries.isEmpty, !query.isEmpty {
                            ContentUnavailableView.search(text: query).padding(.top, 48)
                        } else if entries.isEmpty, isHistory {
                            ContentUnavailableView(L10n.text("No Recent Videos"), systemImage: "clock", description: Text(L10n.text("Videos you watch are listed here. Nothing is recorded in Incognito Mode."))).padding(.top, 48)
                        } else if entries.isEmpty, isDownloads {
                            ContentUnavailableView(L10n.text("video.downloads.empty"), systemImage: "arrow.down.circle", description: Text(L10n.text("video.downloads.emptyHint"))).padding(.top, 48)
                        } else if entries.isEmpty {
                            ContentUnavailableView(L10n.text("No Videos"), systemImage: "bookmark", description: Text(L10n.text("Hold a video to save it, or choose Save to Folder from its menu."))).padding(.top, 48)
                        } else if !layout.lines.isEmpty {
                            ArtworkGrid(mode: .video, rows: true) { style in
                                let _ = (gridColumns.value = style.columns)
                                ForEach(MediaRow.rows(layout.lines, columns: style.columns)) { row in
                                    Group {
                                        switch row {
                                        case .cards(let cards):
                                            HStack(alignment: .top, spacing: style.spacing) {
                                                ForEach(cards) { cell($0).frame(width: style.width) }
                                            }.frame(maxWidth: .infinity, alignment: .leading)
                                        case .group(let group):
                                            MediaGroupStrip(group: group, library: .videos, ratio: 16 / 9, open: { openedGroup = group.page }) { cell($0) }
                                        }
                                    }.id(row.id)
                                }
                            }
                        } else {
                            ArtworkGrid(mode: .video) { _ in
                                ForEach(entries) { cell($0) }
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("video.folder.bottom")
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                guard !queryLoaded else { return }
                queryLoaded = true
                if case .search(let text) = kind { query = text }
                if showsArrangement || groupPage != nil { arrangement = MediaArrangement.stored(.videos, folder: arrangementFolder) }
            }
            .navigationDestination(item: $openedGroup) { VideoFolderContentsView(kind: kind, groupPage: $0) }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // As comics' folders lay out their bar: Select, Quick Jump, then the site menu last.
                    AppToolbarActions {
                        Button { selecting.toggle(); selection.removeAll() } label: { Image(systemName: selecting ? "xmark" : "checkmark.circle") }
                            .disabled(entries.isEmpty && !selecting)
                            .accessibilityLabel(L10n.text(selecting ? "Done" : "Select")).accessibilityIdentifier("video.select")
                        if selecting {
                            Button { selection = Set(entries.map(\.id)) } label: { Image(systemName: "checkmark.circle.fill") }.accessibilityLabel(L10n.text("Select All"))
                            if !isHistory {
                                Menu {
                                    ForEach(store.shownFolders(unfiledName: L10n.text("Uncategorized"))) { target in
                                        Button(target.name) { store.move(chosen(entries), to: target.id); selection.removeAll(); selecting = false }
                                    }
                                } label: { Image(systemName: "folder") }.disabled(selection.isEmpty).accessibilityLabel(L10n.text("Move to Another Folder"))
                            }
                            Button(role: .destructive) { confirmingDelete = true } label: { Image(systemName: "trash") }
                                .disabled(selection.isEmpty).accessibilityLabel(L10n.text("Delete")).accessibilityIdentifier("video.deleteSelected")
                        } else {
                            SavedJumpMenu(identifier: "video.folder.jump", top: {
                                searchFocused = false; proxy.scrollTo("video.folder.top", anchor: .top)
                            }, bottom: {
                                searchFocused = false; proxy.scrollTo("video.folder.bottom", anchor: .bottom)
                            }, groups: layout.lines.contains(where: { if case .group = $0 { true } else { false } }) ? {
                                searchFocused = false; showGroups = true
                            } : nil)
                            .disabled(entries.isEmpty)
                            VideoSiteMenu(compact: true)
                        }
                    }
                }
            }
            .appSheet(isPresented: $showGroups, onDismiss: {
                if let target = pendingGroupJump { proxy.scrollTo(target, anchor: .top); pendingGroupJump = nil }
            }) {
                SavedGroupJumpView(groups: SavedGroupDestination.media(layout.lines), identifier: "video", countText: { L10n.text("%@ videos", $0.formatted()) }) { target in
                    pendingGroupJump = target; showGroups = false
                }
            }
            .alert(L10n.text("Delete Selected Items?"), isPresented: $confirmingDelete) {
                Button(L10n.text("Delete"), role: .destructive) {
                    let items = chosen(entries)
                    // In Downloads a video goes with its file; a download still coming is cancelled.
                    if isDownloads { for item in items { if store.isKept(item) { store.unsave(item) } else { downloads.remove(item) } } }
                    else if isHistory { for item in items { store.forget(item) } } else { store.unsave(items) }
                    selection.removeAll(); selecting = false
                }
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(isDownloads ? L10n.text("Videos in Downloads are deleted with their downloaded files.") : isHistory ? L10n.text("They leave Recent Videos, and the place you left each one is forgotten. Saved videos stay saved.")
                     : L10n.text("%@ videos will be removed from Saved.", selection.count.formatted()))
            }
        }
        .videoMiniClearance()
        .accessibilityIdentifier("video.folderContents")
    }

    private func chosen(_ entries: [Entry]) -> [VideoItem] { entries.filter { selection.contains($0.id) }.map(\.item) }

    /// The lines the fast scroller moves through: a grouped folder's rows, or each video, labelled
    /// by group, else by the folder's sort. Recent Videos and Saved's search are only counted.
    private func fastScroll(_ layout: (items: [Entry], lines: [MediaLine<Entry>])) -> FastScrollSource {
        let memo = gridColumns
        let sort: MediaArrangement.Sort? = groupPage?.grouping == .story ? .title : showsArrangement || groupPage != nil ? arrangement.sort : nil
        return FastScrollSource(key: {
            var hasher = Hasher()
            hasher.combine(layout.items.count); hasher.combine(layout.items.first?.id); hasher.combine(layout.items.last?.id)
            hasher.combine(layout.lines.count); hasher.combine(memo.value); hasher.combine(sort)
            return hasher.finalize()
        }, entries: {
            let heading = FastScrollEntries.mediaHeading(layout.items, sort: sort, facts: { $0.item.arrangementFacts }) { $0.savedAt }
            return layout.lines.isEmpty ? .media(items: layout.items, heading: heading)
                : .media(rows: MediaRow.rows(layout.lines, columns: memo.value), heading: heading)
        })
    }

    private func cell(_ entry: Entry) -> some View {
        VideoLibraryCell(item: entry.item, caption: entry.caption, selection: selecting ? $selection : nil, showsSaved: isHistory) {
            VideoItemMenu(item: entry.item, openUploader: { VideoRouter.shared.open($0) })
            if isHistory {
                Button(role: .destructive) { store.forget(entry.item) } label: { Label(L10n.text("Remove from History"), systemImage: "clock.badge.xmark") }
            }
        }
    }
}

/// The folder list a saved video is filed from, the same sheet the other libraries show.
struct VideoFolderPicker: View {
    let item: VideoItem
    private var store: VideoStore { .shared }
    var body: some View {
        let current = store.folderID(of: item)
        FolderPickerSheet(rows: store.shownFolders(unfiledName: L10n.text("Uncategorized")).map {
            FolderPickerRow(id: $0.id, name: $0.name, color: $0.color, isCurrent: $0.id == current)
        }, identifier: "video.pickFolder", pick: { row in
            store.move(item, to: row.id)
            VideoActions.filed(item, in: VideoFolder(id: row.id, name: row.name, position: 0))
        }, create: { _ in }, named: { name in
            guard let folder = store.addFolder(name) else { return }
            store.move(item, to: folder.id)
            VideoActions.filed(item, in: folder)
        })
    }
}

/// Puts the folders in the person's own order.
struct VideoFolderOrderView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [VideoFolder] = []
    var body: some View {
        NavigationStack {
            List {
                ForEach(entries) { Text($0.name) }
                    .onMove { from, to in entries.move(fromOffsets: from, toOffset: to) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(L10n.text("Reorder Folders")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Save")) { VideoStore.shared.reorderFolders(entries.map(\.id)); dismiss() } }
            }
            .onAppear { entries = VideoStore.shared.folders }
        }
    }
}

/// The whole of Up Next, as comics mode lists its own: reorder, swipe away, save, or tap a video to play it.
struct VideoQueueView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingClear = false
    private var store: VideoStore { .shared }

    var body: some View {
        NavigationStack {
            Group {
                if store.queue.isEmpty {
                    ContentUnavailableView(L10n.text("video.upNextEmpty"), systemImage: "text.line.last.and.arrowtriangle.forward",
                                           description: Text(L10n.text("video.upNextHint")))
                } else {
                    List {
                        Section {
                            ForEach(store.queue) { item in
                                HStack(spacing: 8) {
                                    Button {
                                        store.dequeue(item)
                                        dismiss()
                                        VideoPlayback.shared.open(item)
                                    } label: { row(item) }
                                        .buttonStyle(.plain)
                                        .accessibilityIdentifier("video.queue.item.\(item.key)")
                                    saveButton(item)
                                }
                            }
                            .onMove { store.moveQueue(from: $0, to: $1) }
                            .onDelete { offsets in for item in offsets.map({ store.queue[$0] }) { store.dequeue(item) } }
                        } footer: {
                            Text(L10n.text("video.upNextFooter"))
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle(L10n.text("video.upNext"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(L10n.text("Done")) { dismiss() } }
                if !store.queue.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L10n.text("Delete All"), role: .destructive) { confirmingClear = true }
                            .tint(.red)
                            .accessibilityIdentifier("video.queue.deleteAll")
                    }
                }
            }
            .confirmationDialog(L10n.text("Delete All"), isPresented: $confirmingClear, titleVisibility: .hidden) {
                Button(L10n.text("Delete All"), role: .destructive) { store.clearQueue() }
            }
        }
        .accessibilityIdentifier("video.queue")
    }

    private func row(_ item: VideoItem) -> some View {
        HStack(spacing: 12) {
            Color.black.frame(width: 82, height: 46).overlay { VideoThumbnail(item: item) }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.body.weight(.medium)).lineLimit(2)
                let byline = [item.uploader?.name, item.duration > 0 ? VideoFormat.duration(item.duration) : nil].compactMap { $0 }.joined(separator: " · ")
                if !byline.isEmpty { Text(byline).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    /// Saves the video or takes it out of the library, as holding it does in a list.
    private func saveButton(_ item: VideoItem) -> some View {
        let saved = store.isSaved(item)
        return Button { store.toggleSaved(item); UISelectionFeedbackGenerator().selectionChanged() } label: {
            Image(systemName: saved ? "bookmark.fill" : "bookmark")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(saved ? Color.yellow : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(L10n.text(saved ? "Remove from Saved" : "Save"))
        .accessibilityIdentifier("video.queue.save.\(item.key)")
    }
}

/// Video mode's own settings.
struct VideoSettingsView: View {
    @SwiftUI.AppStorage("video.previews", store: ContentPreferences.defaults) private var previews = VideoPreferences.Previews.always.rawValue
    @SwiftUI.AppStorage("video.quality", store: ContentPreferences.defaults) private var quality = 0
    @SwiftUI.AppStorage("video.autoplayNext", store: ContentPreferences.defaults) private var autoplaysNext = true
    @SwiftUI.AppStorage("video.skip", store: ContentPreferences.defaults) private var skip = 10
    @SwiftUI.AppStorage("video.pip", store: ContentPreferences.defaults) private var pictureInPicture = false
    @SwiftUI.AppStorage(VideoPreferences.keepsControlsKey, store: ContentPreferences.defaults) private var keepsControls = false
    @SwiftUI.AppStorage(VideoCardAction.doubleTapKey, store: ContentPreferences.defaults) private var doubleTap = VideoCardAction.upNext.rawValue
    @SwiftUI.AppStorage(VideoCardAction.holdKey, store: ContentPreferences.defaults) private var hold = VideoCardAction.save.rawValue
    @SwiftUI.AppStorage("video.showsRecentInSaved", store: ContentPreferences.defaults) private var showsRecent = true
    @SwiftUI.AppStorage("video.download.quality", store: ContentPreferences.defaults) private var downloadQuality = 720
    @SwiftUI.AppStorage("video.download.wifi", store: ContentPreferences.defaults) private var downloadsOnWiFi = true
    @State private var confirmingDeleteDownloads = false
    @State private var muted = VideoPlayback.shared.isMuted
    @State private var cleared = false

    var body: some View {
        Form {
            Section {
                Toggle(L10n.text("Start Without Sound"), isOn: $muted)
                    .onChange(of: muted) { _, value in VideoPlayback.shared.isMuted = value }
                Picker(L10n.text("Picture Quality"), selection: $quality) {
                    Text(L10n.text("Automatic")).tag(0)
                    ForEach([1080, 720, 480, 240], id: \.self) { Text(verbatim: "\($0)p").tag($0) }
                }
                Picker(L10n.text("Double-Tap Skips"), selection: $skip) {
                    ForEach([5, 10, 15, 30], id: \.self) { Text(L10n.text("%@ seconds", String($0))).tag($0) }
                }
                Toggle(L10n.text("Play the Next Video"), isOn: $autoplaysNext)
                Toggle(L10n.text("Picture in Picture"), isOn: $pictureInPicture)
                Toggle(L10n.text("Keep Controls Visible"), isOn: $keepsControls).accessibilityIdentifier("video.settings.keepsControls")
            } header: { Text(L10n.text("Playback")) } footer: {
                Text(L10n.text("Automatic chooses a smaller picture on mobile data and in Low Data Mode. Picture in Picture keeps a video playing in a small window when you leave the app."))
            }
            Section {
                Picker(L10n.text("Preview Clips"), selection: $previews) {
                    Text(L10n.text("video.always")).tag(VideoPreferences.Previews.always.rawValue)
                    Text(L10n.text("Wi-Fi Only")).tag(VideoPreferences.Previews.wifi.rawValue)
                    Text(L10n.text("Never")).tag(VideoPreferences.Previews.never.rawValue)
                }
                Toggle(L10n.text("Show Recent Videos in Saved"), isOn: $showsRecent)
            } header: { Text(L10n.text("Lists")) } footer: {
                Text(L10n.text("A preview clip plays, without sound, in the card resting in the middle of the screen. Columns and spacing are set in Settings > Appearance."))
            }
            Section {
                Picker(L10n.text("Double Tap"), selection: $doubleTap) {
                    ForEach(VideoCardAction.doubleTapChoices) { Text($0.title).tag($0.rawValue) }
                }
                Picker(L10n.text("Touch and Hold"), selection: $hold) {
                    ForEach(VideoCardAction.holdChoices) { Text($0.title).tag($0.rawValue) }
                }
            } header: { Text(L10n.text("Thumbnail Gestures")) } footer: {
                Text(L10n.text("A tap plays the video. With No Action for a double tap, a tap plays at once."))
            }
            Section {
                Picker(L10n.text("video.download.quality"), selection: $downloadQuality) {
                    ForEach([1080, 720, 480, 240], id: \.self) { Text(verbatim: "\($0)p").tag($0) }
                }
                Toggle(L10n.text("video.download.wifi"), isOn: $downloadsOnWiFi)
                    .onChange(of: downloadsOnWiFi) { _, _ in VideoDownloads.shared.run() }
                LabeledContent(L10n.text("video.download.storage"), value: ByteCountFormatter.string(fromByteCount: VideoDownloads.shared.totalBytes, countStyle: .file))
                Button(L10n.text("video.download.deleteAll"), role: .destructive) { confirmingDeleteDownloads = true }
                    .disabled(VideoDownloads.shared.entries.isEmpty)
            } header: { Text(L10n.text("video.downloads")) } footer: { Text(L10n.text("video.download.footer")) }
            Section {
                Button(cleared ? L10n.text("Cleared") : L10n.text("Clear Picture Cache")) {
                    Task { await VideoThumbnailCache.shared.clear(); cleared = true }
                }.disabled(cleared)
            } footer: {
                Text(L10n.text("Pictures of videos in your library are kept."))
            }
        }
        .confirmationDialog(L10n.text("video.download.deleteAll"), isPresented: $confirmingDeleteDownloads, titleVisibility: .visible) {
            Button(L10n.text("video.download.deleteAll"), role: .destructive) { VideoDownloads.shared.removeAll() }
        }
        .navigationTitle(L10n.text("Video Playback"))
        .navigationBarTitleDisplayMode(.inline)
        .videoMiniClearance()
        .accessibilityIdentifier("video.settings")
    }
}

private struct VideoSiteEdit: Identifiable { let site: VideoSite; var id: String { site.id } }

/// The connected video websites, listed as image mode lists its servers: tap to browse one, the
/// slider opens its own settings (where its sign-in is), swipe to disconnect.
struct VideoSitesView: View {
    @State private var editing: VideoSiteEdit?
    @State private var connecting = false
    @State private var disconnecting: VideoSite?
    private var store: VideoStore { .shared }
    var body: some View {
        List {
            Section {
                ForEach(store.sites) { site in
                    HStack {
                        Button { store.select(site) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: site.id == store.selectedSite?.id ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(site.name).foregroundStyle(.primary)
                                    Text(site.baseURL.host ?? "").font(.footnote).foregroundStyle(.secondary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                        Button { editing = .init(site: site) } label: { Image(systemName: "slider.horizontal.3") }
                            .buttonStyle(.borderless).accessibilityLabel(L10n.text("Edit") + " " + site.name)
                            .accessibilityIdentifier("video.editSite")
                    }.padding(.vertical, 4).swipeActions {
                        Button(L10n.text("Delete"), role: .destructive) { disconnecting = site }
                    }
                }
                Button(L10n.text("Connect a Website"), systemImage: "plus") { connecting = true }.accessibilityIdentifier("video.connectSite")
            } header: { Text(L10n.text("Servers")) } footer: { Text(L10n.text("video.sites.footer")) }
        }
        .navigationTitle(L10n.text("Website Connection")).navigationBarTitleDisplayMode(.inline)
        .appSheet(item: $editing) { VideoSiteSettingsView(site: $0.site) }
        .appSheet(isPresented: $connecting) { WebsiteConnectionEditor(server: nil) }
        .confirmationDialog(L10n.text("Delete Server?"), isPresented: Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }), titleVisibility: .visible) {
            Button(L10n.text("Delete"), role: .destructive) { if let disconnecting { store.disconnect(disconnecting) }; disconnecting = nil }
        } message: { Text(L10n.text("video.sites.deleteNote")) }
        .videoMiniClearance()
        .accessibilityIdentifier("video.sites")
    }
}

/// One video website's own settings: its name and address, and its account, as an image server's
/// editor and a comics website's page keep theirs.
struct VideoSiteSettingsView: View {
    let site: VideoSite
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var signingIn = false
    @State private var signedIn = false
    @State private var importing = false
    @State private var importMessage: String?
    @State private var downloadsHLS = false
    private var store: VideoStore { .shared }
    /// The account is the chosen website's; opening another website's settings shows it signed out until it is chosen.
    private var isChosen: Bool { store.selectedSite?.id == site.id }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(L10n.text("Website Address"), value: site.baseURL.host ?? "")
                    LabeledContent(L10n.text("Name")) {
                        TextField(L10n.text("Name"), text: $name, prompt: Text(site.domain)).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("video.siteName")
                    }
                }
                Section {
                    Toggle(L10n.text("video.download.hls"), isOn: $downloadsHLS)
                        .onChange(of: downloadsHLS) { _, value in VideoPreferences.setDownloadsHLS(value, site: site.id) }
                        .accessibilityIdentifier("video.download.hls")
                } footer: { Text(L10n.text("video.download.hls.footer")) }
                Section {
                    if signedIn {
                        LabeledContent(L10n.text("video.account"), value: VideoAccount.name ?? L10n.text("video.account.signedIn"))
                        Button {
                            importing = true; importMessage = nil
                            Task {
                                do {
                                    let result = try await VideoAccountImport.run(folderName: L10n.text("video.account.favoritesFolder"))
                                    importMessage = L10n.text("video.account.imported", String(result.videos), String(result.people))
                                } catch { importMessage = VideoText.message(error as? VideoError ?? .blocked).detail }
                                importing = false
                            }
                        } label: {
                            HStack {
                                Text(L10n.text("video.account.import"))
                                if importing { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(importing).accessibilityIdentifier("video.account.import")
                        if let importMessage { Text(importMessage).font(.footnote).foregroundStyle(.secondary) }
                        Button(L10n.text("Sign Out"), role: .destructive) { VideoAccount.signOut() }.accessibilityIdentifier("video.signOut")
                    } else {
                        // Signing in browses this website from then on, since the account is its own.
                        Button(L10n.text("Sign In to Website")) { store.select(site); signingIn = true }.accessibilityIdentifier("video.signInButton")
                    }
                } header: { Text(L10n.text("video.account")) } footer: { Text(L10n.text("video.account.footer")) }
            }
            .navigationTitle(site.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Save")) { store.rename(site, to: name); dismiss() } }
            }
            .appSheet(isPresented: $signingIn) { VideoSignInView { } }
            .onAppear {
                name = site.name; signedIn = isChosen && VideoAccount.isSignedIn
                downloadsHLS = VideoPreferences.downloadsHLS(site: site.id, engine: site.engine)
            }
            .onReceive(NotificationCenter.default.publisher(for: VideoAccount.didChange)) { _ in
                signedIn = isChosen && VideoAccount.isSignedIn
                Task { await VideoSources.client(for: site).accountChanged() }
            }
        }
        .accessibilityIdentifier("video.siteSettings")
    }
}
