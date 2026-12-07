import SwiftUI
import GRDB

public struct WorksGridView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    public let folder: Folder?
    public let artist: String?
    private let opensSearch: Bool
    /// One group of a grouped folder, opened from its strip.
    private let groupPage: FolderArrangement.GroupPage?

    @State private var works: [Work] = []
    /// Everything in this folder or search, before the category narrows it.
    @State private var scopeWorks: [Work] = []
    @State private var categories: [WorksLayout.CategoryCount] = []
    @State private var category = ""
    @State private var reloadGeneration = 0
    @State private var similarity: VisualSimilaritySeed?
    @State private var selecting = false
    @State private var selection = Set<Int64>()
    @State private var confirmingDelete = false
    @State private var allFolders: [Folder] = []
    @State private var searchText = ""
    @State private var showAddSheet = false
    @State private var selectedDetailGalleryId: Int64?
    @State private var activeBrowserUrl: String?
    @State private var activeBrowserShowsInformation = false
    @State private var workPendingDelete: Work?
    @State private var workPendingMoveToNewFolder: Work?
    @State private var showNewFolderAlert = false
    @State private var toastMessage: String?
    @State private var showJumpSheet = false
    @State private var pendingJump: Int64?
    @State private var showGroupSheet = false
    @State private var pendingGroupJump: AnyHashable?
    @State private var composingFolder = false
    @State private var arrangement = FolderArrangement()
    /// What a grouped folder shows, in order; empty when it is not grouped.
    @State private var lines: [FolderArrangement.Line] = []
    /// Counts layouts, so the grouped grid cuts its rows once per layout.
    @State private var layoutVersion = 0
    @State private var layoutGeneration = 0
    @State private var rowCache = WorkRowCache()
    /// False until the works are first read; a skeleton stands in until then.
    @State private var loaded = false
    @State private var openedGroup: FolderArrangement.GroupPage?
    @FocusState private var isSearchFocused: Bool

    public init(folder: Folder? = nil, artist: String? = nil) {
        self.folder = folder
        self.artist = artist
        opensSearch = false
        groupPage = nil
    }

    init(search: String) {
        folder = nil
        artist = nil
        opensSearch = true
        groupPage = nil
        _searchText = State(initialValue: search)
    }

    init(folder: Folder?, group: FolderArrangement.GroupPage) {
        self.folder = folder
        artist = nil
        opensSearch = false
        groupPage = group
    }

    private var isPushed: Bool {
        folder != nil || artist != nil || opensSearch || groupPage != nil
    }

    public var body: some View {
        ScrollViewReader { proxy in
        SearchScrollView(text: $searchText, focused: $isSearchFocused, prompt: L10n.text("Search works"), identifier: "works.search", topID: "works.top",
                         fastScroll: fastScroll) {
            EmptyView()
        } controls: {
            HStack {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        if showsCategory { categoryMenu }
                        if showsArrangement { FolderArrangementMenus(arrangement: arrangement, change: arrange) }
                    }
                }
                GridColumnsButton()
            }.padding(.horizontal, 16).padding(.bottom, 8)
        } content: {

                    if !loaded {
                        WorksSkeleton()
                    } else if works.isEmpty, !category.isEmpty, !scopeWorks.isEmpty {
                        ContentUnavailableView {
                            Label(L10n.text("No Works in This Category"), systemImage: "square.stack")
                        } actions: {
                            Button(L10n.text("Show All Categories")) { category = "" }.accessibilityIdentifier("works.allCategories")
                        }.padding(.top, 40)
                    } else if works.isEmpty {
                        ContentUnavailableView(
                            L10n.text("No Works"),
                            systemImage: "square.grid.2x2",
                            description: Text(searchText.isEmpty ? L10n.text("Add a work number to get started.") : L10n.text("No results for '%@'", String(describing: searchText)))
                        )
                        .padding(.top, 40)
                    } else if !lines.isEmpty {
                        ArtworkGrid(mode: .manga, rows: true) { style in
                            ForEach(rowCache.rows(lines, version: layoutVersion, columns: style.columns)) { row in
                                Group {
                                    switch row.content {
                                    case .cards(let cards):
                                        WorkRows(works: cards, spacing: style.spacing) { card(for: $0, style: style) }
                                    case .group(let group):
                                        WorkGroupStrip(group: group, open: { openedGroup = group.page }) { card(for: $0, style: style) }
                                            .accessibilityElement(children: .contain).accessibilityIdentifier("works.group.\(group.id)")
                                    }
                                }.id(row.id)
                            }
                        }
                    } else {
                        ArtworkGrid(mode: .manga) { style in
                            ForEach(works) { work in
                                card(for: work, style: style).id(work.galleryId)
                            }
                        }
                    }
        }
        .scrollDismissesKeyboard(.interactively)
        // Reads the signed-in websites' favorites and the iCloud library again now.
        .refreshable { await env.refreshSavedLibrary() }
        .onChange(of: category) { Task { await relayout() } }
        .navigationDestination(item: $openedGroup) { WorksGridView(folder: folder, group: $0).readingQueueClearance() }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isPushed)
        .toolbarBackground(.hidden, for: .navigationBar)
        .appSheet(item: $similarity) { VisualSimilarityView(seed: $0) }
        .appSheet(item: Binding(
            get: { selectedDetailGalleryId.map { IdentifiableInt64(id: $0) } },
            set: { selectedDetailGalleryId = $0?.id }
        ), onDismiss: { loadWorks() }) { item in
            ContentEntryView(initialUrl: MangaUrls.galleryUrl(for: item.id), siblingIDs: works.map(\.galleryId), willCloseManga: { viewed in
                MangaViewerReturn.restore(openedID: item.id, viewedID: viewed, availableIDs: works.lazy.map(\.galleryId), using: proxy, line: line(for:))
            })
                .presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .appSheet(item: browserSelection(information: true)) { item in
            ContentEntryView(initialUrl: item.id, siblingIDs: works.map(\.galleryId), willCloseManga: { viewed in
                MangaViewerReturn.restore(openedID: GalleryIDParser.parse(item.id).first, viewedID: viewed, availableIDs: works.lazy.map(\.galleryId), using: proxy, line: line(for:))
            })
                .presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .appFullScreenCover(item: browserSelection(information: false)) { item in
            ContentEntryView(initialUrl: item.id, siblingIDs: works.map(\.galleryId), willCloseManga: { viewed in
                MangaViewerReturn.restore(openedID: GalleryIDParser.parse(item.id).first, viewedID: viewed, availableIDs: works.lazy.map(\.galleryId), using: proxy, line: line(for:))
            })
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if isPushed {
                    Button {
                        dismiss()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.backward")
                                .font(.system(size: 14, weight: .bold))
                            Text(groupPage?.title ?? artist ?? folder?.displayName ?? L10n.text(opensSearch ? "Search Results" : "All"))
                                .font(.system(size: 15, weight: .bold))
                        }
                        .foregroundColor(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                } else {
                    LiquidGlassTitleCapsule(L10n.text("All"))
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                AppToolbarActions {
                    Button { selecting.toggle(); selection.removeAll() } label: { Image(systemName: selecting ? "xmark" : "checkmark.circle") }
                        .frame(height: 32).accessibilityLabel(L10n.text(selecting ? "Done" : "Select")).accessibilityIdentifier("works.select")
                    if selecting {
                        Menu {
                            Button(L10n.text("Select All")) { selection = Set(works.map(\.galleryId)) }
                            ForEach(allFolders) { target in
                                Button(target.displayName) {
                                    do {
                                        if let id = target.id { try env.database.moveSelectedWorks(selection, to: id, from: folder?.id) }
                                        selection.removeAll(); selecting = false; loadWorks()
                                    } catch { showToast(error.localizedDescription) }
                                }
                            }
                        } label: { Image(systemName: "folder") }.frame(height: 32).accessibilityLabel(L10n.text("Move to Another Folder"))
                        Button(role: .destructive) { confirmingDelete = true } label: { Image(systemName: "trash") }.frame(height: 32).disabled(selection.isEmpty)
                            .accessibilityLabel(L10n.text("Delete")).accessibilityIdentifier("works.selection.delete")
                    } else {
                    if opensSearch {
                        Button { composingFolder = true } label: { Image(systemName: "folder.badge.plus") }
                            .frame(height: 32).disabled(works.isEmpty).accessibilityLabel(L10n.text("Create Folder from Results")).accessibilityIdentifier("works.createFolder")
                    }
                    SavedJumpMenu(identifier: "works.jump", top: {
                        isSearchFocused = false; proxy.scrollTo("works.top", anchor: .top)
                    }, bottom: {
                        isSearchFocused = false
                        if let id = works.last?.galleryId { proxy.scrollTo(line(for: id), anchor: .bottom) }
                    }, groups: lines.contains(where: { if case .group = $0 { true } else { false } }) ? {
                        isSearchFocused = false; showGroupSheet = true
                    } : nil, savedDate: { isSearchFocused = false; showJumpSheet = true })
                    .disabled(works.isEmpty)
                    // The site menu ends the bar here as on every library screen; adding a work by
                    // its number is in it, as on Saved.
                    ComicSiteMenu(addWork: { showAddSheet = true })
                    }
                }
            }
        }
        .alert(L10n.text("Delete Selected Items?"), isPresented: $confirmingDelete) {
            deleteButtons(selection) { selection.removeAll(); selecting = false }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(deleteMessage(selection))
        }
        .appSheet(isPresented: $showJumpSheet, onDismiss: {
            if let id = pendingJump { proxy.scrollTo(line(for: id), anchor: .top); pendingJump = nil }
        }) {
            savedDateSheet
        }
        .appSheet(isPresented: $showGroupSheet, onDismiss: {
            if let target = pendingGroupJump { proxy.scrollTo(target, anchor: .top); pendingGroupJump = nil }
        }) {
            SavedGroupJumpView(groups: SavedGroupDestination.works(lines), identifier: "works", countText: { L10n.text("%@ works", $0.formatted()) }) { target in
                pendingGroupJump = target; showGroupSheet = false
            }
        }
        .appSheet(isPresented: $showAddSheet, onDismiss: { loadWorks() }) {
            AddWorkSheet()
        }
        .appSheet(isPresented: $composingFolder) { FolderRuleEditor(tag: searchText) }
        .alert(L10n.text("Delete Work"), isPresented: Binding(
            get: { workPendingDelete != nil },
            set: { if !$0 { workPendingDelete = nil } }
        )) {
            if let work = workPendingDelete {
                deleteButtons([work.galleryId]) { workPendingDelete = nil }
            }
            Button(L10n.text("Cancel"), role: .cancel) {
                workPendingDelete = nil
            }
        } message: {
            if let work = workPendingDelete { Text(deleteMessage(work)) }
        }
        .newFolderPrompt(isPresented: $showNewFolderAlert, title: "Create Folder and Move", actionTitle: "Create and Move") { identity in
            if let work = workPendingMoveToNewFolder, let id = try? env.database.folderID(identity: identity),
               let folder = try? env.database.listFolders().first(where: { $0.id == id }) {
                moveWork(work, to: folder)
            }
            workPendingMoveToNewFolder = nil
        }
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.subheadline.bold())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .shadow(radius: 6)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background {
            #if os(iOS)
            NavigationPopGestureEnabler().frame(width: 0, height: 0)
            #endif
        }
        .task(id: WorksQuery(query: searchText, revision: reloadGeneration, active: env.mode == .manga && scenePhase == .active)) {
            await observeWorks()
        }
        }
    }

    @ViewBuilder private func card(for work: Work, style: ArtworkCellStyle) -> some View {
        WorkCardView(work: work)
            .environment(\.artworkRowMarked, selecting)
            .accessibilityIdentifier("works.card.\(work.galleryId)")
            .contentShape(Rectangle())
            .onTapGesture {
                if selecting {
                    if selection.contains(work.galleryId) { selection.remove(work.galleryId) } else { selection.insert(work.galleryId) }
                } else { open(work) }
            }
            .hoverEffect(.highlight)
            .overlay(alignment: .topTrailing) {
                if selecting { Image(systemName: selection.contains(work.galleryId) ? "checkmark.circle.fill" : "circle").font(.system(size: style.fontSize(22, minimum: 12))).foregroundStyle(.white, .blue).padding(style.inset(10)).allowsHitTesting(false).accessibilityHidden(true) }
            }
            // The card is pressed like a button; while selecting, it says whether it is chosen.
            .accessibilityAddTraits(selecting && selection.contains(work.galleryId) ? [.isButton, .isSelected] : .isButton)
            .accessibilityActions { workAccessibilityActions(for: work) }
            .contextMenu {
                workContextMenu(for: work)
            } preview: {
                WorkContextPreview(work: work)
            }
            .draggableWorkLink(work.galleryId)
    }

    private var showsCategory: Bool { categories.count > 1 || !category.isEmpty }
    /// A folder and All are arranged; an artist's works, search results and a group's page are not.
    private var showsArrangement: Bool { artist == nil && !opensSearch && groupPage == nil }
    /// Names this screen in the cache of what screens last showed; a search is not kept.
    private var screenKey: String { "\(folder?.id ?? -1)|\(artist ?? "")|\(groupPage?.id ?? "")" }

    private func arrange(_ next: FolderArrangement) {
        arrangement = next
        Task { await relayout() }
        do { try env.database.setArrangement(next, folderId: folder?.id) } catch { showToast(error.localizedDescription) }
    }

    /// The lines the fast scroller moves through: a grouped folder's rows (a group's strip is one),
    /// or each work. Labelled by group, else by what the works are sorted by.
    private var fastScroll: FastScrollSource {
        let lines = lines, works = works, version = layoutVersion, cache = rowCache, sort = labelSort
        return FastScrollSource(key: {
            var hasher = Hasher()
            hasher.combine(version); hasher.combine(cache.lastColumns); hasher.combine(sort); hasher.combine(works.count)
            return hasher.finalize()
        }, entries: {
            lines.isEmpty ? .works(works, sort: sort) : .works(rows: cache.rows(lines, version: version, columns: cache.lastColumns), sort: sort)
        })
    }

    /// The order the works are shown in: the folder's sort, a story's parts by title, and the
    /// library's own newest-first order for an artist's works and search results.
    private var labelSort: FolderArrangement.Sort {
        if let groupPage { return groupPage.grouping == .story ? .title : arrangement.sort }
        return showsArrangement ? arrangement.sort : .saved
    }

    /// The row that shows a work, which a grouped grid scrolls to.
    private func line(for galleryID: Int64) -> Int64 {
        guard !lines.isEmpty,
              let row = rowCache.rows(lines, version: layoutVersion, columns: rowCache.lastColumns).first(where: { $0.contains(galleryID) }) else { return galleryID }
        return row.id
    }

    /// Lays out what was read off the main thread; a newer layout started meanwhile wins.
    @MainActor private func relayout() async {
        layoutGeneration += 1
        let generation = layoutGeneration
        let scope = scopeWorks, category = category, page = groupPage
        let arranged = showsArrangement || page != nil ? arrangement : nil
        let layout = await Task.detached(priority: .userInitiated) {
            WorksLayout.make(scope: scope, category: category, arrangement: arranged, page: page)
        }.value
        guard generation == layoutGeneration else { return }
        show(layout)
        if searchText.isEmpty, category.isEmpty {
            WorksScreenCache.store(.init(scope: scope, folders: allFolders, arrangement: arrangement, layout: layout), for: screenKey)
        }
    }

    private func show(_ layout: WorksLayout) {
        categories = layout.categories
        works = layout.works
        lines = layout.lines
        layoutVersion += 1
        loaded = true
    }

    /// Reads the works, then again whenever the library changes. Covers and saves arrive in bursts
    /// that each touch the works table, so a change waits a moment and one read covers the burst:
    /// a folder of thousands is not read again for every cover.
    @MainActor private func observeWorks() async {
        guard env.mode == .manga, scenePhase == .active else { return }
        let query = searchText
        let folderID = folder?.id
        let selectedArtist = artist
        let cacheKey = query.isEmpty ? screenKey : nil
        // Coming back into a folder shows what it showed last while it is read again.
        if !loaded, let cacheKey, let entry = WorksScreenCache.entry(cacheKey) {
            scopeWorks = entry.scope
            allFolders = entry.folders
            arrangement = entry.arrangement
            show(entry.layout)
        }
        do {
            // Cancel superseded searches before scanning a large local library.
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
            let writer = env.database.dbWriter
            // Started before the first read, so a change during it is not missed.
            let changes = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
                let observation = DatabaseRegionObservation(tracking: Table("works"), Table("folder_works"), Table("folders"), Table("library_order"))
                let cancellable = observation.start(in: writer, onError: { _ in continuation.finish() }, onChange: { _ in continuation.yield() })
                continuation.onTermination = { _ in cancellable.cancel() }
            }
            var pending = changes.makeAsyncIterator()
            var previous: WorkSnapshot?
            while true {
                let snapshot = try await writer.read { db -> WorkSnapshot in
                    let works = try AppDatabase.fetchWorks(db, folderId: folderID, query: query, artist: selectedArtist, withFolders: false)
                    let folders = try AppDatabase.fetchFolders(db)
                    let arrangement = try AppDatabase.fetchArrangement(db, folderId: folderID)
                    return WorkSnapshot(works: works, folders: folders, arrangement: arrangement)
                }
                try Task.checkCancellation()
                if snapshot != previous {
                    previous = snapshot
                    scopeWorks = snapshot.works
                    if showsArrangement || groupPage != nil { arrangement = snapshot.arrangement }
                    if allFolders != snapshot.folders { allFolders = snapshot.folders }
                    await relayout()
                }
                guard await pending.next() != nil else { break }
                try await Task.sleep(for: .milliseconds(400))
            }
        } catch is CancellationError { }
        catch { showToast(error.localizedDescription) }
    }

    private var categoryMenu: some View {
        BrowseFilterMenu(title: category.isEmpty ? L10n.text("Category") : GalleryCategory.title(category), icon: "square.stack") {
            Picker(L10n.text("Category"), selection: $category) {
                Text(L10n.text("All Categories")).tag("")
                ForEach(categories, id: \.key) { item in
                    Text(L10n.text("%@ (%@)", GalleryCategory.title(item.key), item.count.formatted())).tag(item.key)
                }
            }
        }
        .accessibilityIdentifier("works.category")
    }

    private func browserSelection(information: Bool) -> Binding<IdentifiableString?> {
        Binding(get: {
            activeBrowserShowsInformation == information ? activeBrowserUrl.map { IdentifiableString(id: $0) } : nil
        }, set: { item in
            if activeBrowserShowsInformation == information { activeBrowserUrl = item?.id }
        })
    }
    /// A saved number names the same work on every connected website.
    private func open(_ work: Work) {
        // Opens where it still is: the website it came from comes right after the checked one.
        SiteFallbackContent.shared.prefer(work.site, for: work.galleryId)
        openManga(for: work.galleryId)
    }
    private func openManga(for galleryId: Int64) {
        let opening = MangaThumbnailOpening.stored()
        activeBrowserShowsInformation = opening == .information
        activeBrowserUrl = opening.url(for: galleryId)
    }

    private struct WorkSnapshot: Equatable {
        let works: [Work]
        let folders: [Folder]
        let arrangement: FolderArrangement
    }

    private struct WorksQuery: Hashable {
        let query: String
        let revision: Int
        let active: Bool
    }

    private func loadWorks() {
        reloadGeneration += 1
    }

    private func moveWork(_ work: Work, to targetFolder: Folder) {
        guard let targetId = targetFolder.id else { return }
        do {
            try env.database.moveWorkToFolder(
                galleryId: work.galleryId,
                targetFolderId: targetId,
                currentFolderId: folder?.id
            )
            loadWorks()
            showToast(L10n.text("Moved to folder '%@'", String(describing: targetFolder.displayName)))
        } catch {
            print("Failed to move work: \(error)")
        }
    }

    private func showToast(_ message: String) {
        toastMessage = message
        AccessibilityNotification.Announcement(message).post()
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastMessage == message {
                toastMessage = nil
            }
        }
    }

    /// Delete, or with favorites a website keeps in step, a choice of taking them off the website too.
    @ViewBuilder
    private func deleteButtons(_ ids: Set<Int64>, done: @escaping () -> Void) -> some View {
        if env.syncedSiteFavorites(among: ids) {
            Button(L10n.text("Delete Here and on Website"), role: .destructive) { delete(ids, keepOnWebsite: false); done() }
                .accessibilityIdentifier("works.delete.everywhere")
            Button(L10n.text("Delete in App Only"), role: .destructive) { delete(ids, keepOnWebsite: true); done() }
                .accessibilityIdentifier("works.delete.appOnly")
        } else {
            Button(L10n.text("Delete"), role: .destructive) { delete(ids, keepOnWebsite: false); done() }
        }
    }

    private var savedDateSheet: some View {
        SavedDateView(months: WorkMonthDestination.make(works), runs: WorkSaveBatch.make(works),
                      broughtIn: env.siteFavoritesSetUpTimes, identifier: "works", jump: { id in
            pendingJump = id; showJumpSheet = false
        }, select: { ids in
            selection = Set(ids); selecting = true
            pendingJump = works.first { selection.contains($0.galleryId) }?.galleryId
            showJumpSheet = false
        })
    }

    private func deleteMessage(_ work: Work) -> String {
        let question = L10n.text("Delete this work (number: %@)?", String(describing: String(work.galleryId))) + downloadsNote([work.galleryId])
        guard env.syncedSiteFavorites(among: [work.galleryId]) else { return question }
        return question + "\n" + L10n.text("It is also a favorite on a website synced with your folders.")
    }

    private func deleteMessage(_ ids: Set<Int64>) -> String {
        let count = L10n.text("%@ works will be deleted.", ids.count.formatted()) + downloadsNote(ids)
        return env.syncedSiteFavorites(among: ids) ? count + "\n" + L10n.text("Some of them are favorites on a website synced with your folders.") : count
    }

    /// Deleting from Downloads deletes the downloaded files as well.
    private func downloadsNote(_ ids: Set<Int64>) -> String {
        let inDownloads = ids.contains { DownloadStore.shared.isDownloaded($0) && (try? env.database.isOnlyInDownloads(galleryId: $0)) == true }
        return inDownloads ? "\n" + L10n.text("Works in Downloads are deleted with their downloaded files.") : ""
    }

    private func delete(_ ids: Set<Int64>, keepOnWebsite: Bool) {
        do { try env.deleteSavedWorks(ids, keepOnWebsite: keepOnWebsite); loadWorks() }
        catch { showToast(error.localizedDescription) }
    }

    private static func cover(of work: Work) -> UIImage? {
        guard work.thumbStatus == "ready", let path = work.thumbPath else { return nil }
        return LocalThumbnailCache.shared.image(forPath: path) ?? UIImage(contentsOfFile: path)
    }
    /// The hold menu's commands, for VoiceOver's Actions and Voice Control. A folder is chosen in the menu itself.
    @ViewBuilder private func workAccessibilityActions(for work: Work) -> some View {
        if env.readingQueue.contains(work.galleryId) {
            Button(L10n.text("Remove from Up Next")) { env.readingQueue.remove(work.galleryId) }
        } else {
            Button(L10n.text("Add to Up Next")) { _ = env.readingQueue.add(ReadingQueueItem(work: work), cover: Self.cover(of: work)) }
        }
        Button(L10n.text("Work Details")) { selectedDetailGalleryId = work.galleryId }
        Button(L10n.text("Find works with a similar art style")) { similarity = .init(work: work) }
        Button(L10n.text("Delete")) { workPendingDelete = work }
    }

    @ViewBuilder
    private func workContextMenu(for work: Work) -> some View {
        if env.readingQueue.contains(work.galleryId) {
            Button(L10n.text("Remove from Up Next"), systemImage: "minus.circle") { env.readingQueue.remove(work.galleryId) }
        } else {
            Button(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward") {
                if env.readingQueue.add(ReadingQueueItem(work: work), cover: Self.cover(of: work)) { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            }
        }
        Button(L10n.text("Find works with a similar art style"), systemImage: "photo.on.rectangle.angled") { similarity = .init(work: work) }
        Menu {
            Button {
                workPendingMoveToNewFolder = work
                showNewFolderAlert = true
            } label: {
                Label(L10n.text("Create New Folder…"), systemImage: "folder.badge.plus")
            }

            Divider()

            ForEach(allFolders) { targetFolder in
                Button {
                    moveWork(work, to: targetFolder)
                } label: {
                    HStack {
                        Text(targetFolder.displayName)
                        if targetFolder.id == folder?.id {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Label(L10n.text("Move to Another Folder"), systemImage: "folder")
        }

        Button {
            selectedDetailGalleryId = work.galleryId
        } label: {
            Label(L10n.text("Work Details"), systemImage: "info.circle")
        }

        Button {
            UIPasteboard.general.string = String(work.galleryId)
            showToast(L10n.text("Copied work number %@", String(describing: String(work.galleryId))))
        } label: {
            Label(L10n.text("Copy Work Number (%@)", String(describing: String(work.galleryId))), systemImage: "doc.on.doc")
        }

        Button(role: .destructive) {
            workPendingDelete = work
        } label: {
            Label(L10n.text("Delete"), systemImage: "trash")
        }
    }

}

extension View {
    @ViewBuilder
    func trackScrollGeometry(onScroll: @escaping (CGFloat, CGFloat) -> Void) -> some View {
        if #available(iOS 18.0, *) {
            self.onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y
            } action: { oldY, newY in
                onScroll(oldY, newY)
            }
        } else {
            self
        }
    }
}

#if os(iOS)
final class PopGestureController: UIViewController, UIGestureRecognizerDelegate {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.interactivePopGestureRecognizer?.delegate = self
        navigationController?.interactivePopGestureRecognizer?.isEnabled = true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        return (navigationController?.viewControllers.count ?? 0) > 1
    }
}

struct NavigationPopGestureEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> PopGestureController {
        PopGestureController()
    }
    func updateUIViewController(_ uiViewController: PopGestureController, context: Context) {}
}
#endif






/// Accumulate movement so slow drags and 120 Hz displays behave like fast swipes.
/// This is intentionally not observable: only a visibility change redraws the view.
final class ScrollSearchVisibility {
    static let jump: CGFloat = 600
    private var travel: CGFloat = 0
    /// `top` is how far down the list the header always shows: hiding it there would leave a gap.
    func update(oldY: CGFloat, newY: CGFloat, focused: Bool, top: CGFloat = 15) -> Bool? {
        if focused || newY <= top { travel = 0; return true }
        let delta = newY - oldY
        // A jump no finger makes in one frame is the list putting its lines back, as a long comics
        // list does when it lets go of its first works; the header stays as it is.
        guard abs(delta) > 0.1, abs(delta) < Self.jump else { return nil }
        if travel * delta < 0 { travel = delta } else { travel += delta }
        if travel >= 32 { travel = 0; return false }
        if travel <= -24 { travel = 0; return true }
        return nil
    }
}

/// Where the shared search field sits in a list, and when it tucks itself away.
enum SearchFieldPlacement {
    /// The field's full height in the list: the capsule and its margins.
    static let height: CGFloat = 56

    /// Where a list resting near its top settles: shown when pulled down past half the field, tucked
    /// away otherwise. Nil once the list rests below the field, or with the field fully in view or out.
    /// `revealed` is how much of the field shows above the content.
    static func settle(revealed: CGFloat) -> Bool? {
        guard revealed > 0.5, revealed < height - 0.5 else { return nil }
        return revealed >= height / 2
    }

    /// Whether a list that has just appeared or grown should tuck the field away: only while nobody
    /// has used the list or the field yet, nothing is typed, and the field still shows.
    static func tucksAway(settled: Bool, focused: Bool, text: String, revealed: CGFloat) -> Bool {
        !settled && !focused && text.isEmpty && revealed > 0.5
    }

    /// How opaque the field is while partly revealed: clear once a third of it is under the bar.
    static func opacity(revealed: CGFloat) -> Double {
        Double(min(1, max(0, (3 * revealed - height) / (2 * height))))
    }
}

/// Every viewing-mode list's search field and the choices under it (category, sort, language…), in
/// all three modes: they float above the content, slide away as the list is scrolled down and come
/// back as soon as it is scrolled up, as they did before Saved and Explore shared this view. What the
/// field offers under itself while it has focus differs by screen; the header and how it shows does not.
struct SearchScrollView<Content: View, Panel: View, Controls: View>: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let prompt: String
    let identifier: String
    /// A list that cannot be searched shows its controls and content alone.
    var showsField: Bool
    var submit: () -> Void
    /// Shown under the field while it has focus, such as search history or suggestions.
    let panel: () -> Panel
    /// The choices under the field, which hide and show with it.
    let controls: () -> Controls
    let content: () -> Content
    /// What "Jump to Top" scrolls to: the very top, with the header's room above the content.
    let topID: AnyHashable
    /// A Saved folder's lines, for the handle a long list can be dragged through; nil has none.
    let fastScroll: FastScrollSource?

    init(text: Binding<String>, focused: FocusState<Bool>.Binding, prompt: String, identifier: String, showsField: Bool = true,
         topID: AnyHashable = "search.top", fastScroll: FastScrollSource? = nil, submit: @escaping () -> Void = {}, @ViewBuilder panel: @escaping () -> Panel,
         @ViewBuilder controls: @escaping () -> Controls, @ViewBuilder content: @escaping () -> Content) {
        _text = text; self.focused = focused; self.prompt = prompt; self.identifier = identifier; self.topID = topID; self.fastScroll = fastScroll
        self.showsField = showsField; self.submit = submit; self.panel = panel; self.controls = controls; self.content = content
    }

    /// Read on every frame of a scroll, so kept out of SwiftUI's state: the content is not redrawn as
    /// it moves, and only the header redraws when it hides or shows.
    @State private var tracker = SearchHeaderTracker()
    /// The same for the fast scroller: only the handle redraws as the list moves.
    @State private var fastTracker = FastScrollTracker()
    private let space = "search.scroll"

    var body: some View {
        // The header is the scroll view's sibling, not its overlay: the system treats an overlay on a
        // scroll view like a bar and shades the content under it.
        ScrollViewReader { proxy in
        ZStack(alignment: .top) {
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).modifier(SearchHeaderAnchor(tracker: tracker, space: space))
                    // Room for the header, so a list at rest starts where it did when the field scrolled
                    // with it. A space in the content rather than a content margin: the scroll view's top
                    // inset is left as it was.
                    SearchHeaderSpace(tracker: tracker).id(topID)
                    VStack(spacing: 0) { content() }
                }
                .modifier(FastScrollContentGeometry(tracker: fastTracker, space: space, enabled: fastScroll != nil))
            }
            .coordinateSpace(name: space)
            .modifier(SearchHeaderScrolling(tracker: tracker))
            .modifier(FastScrollGeometry(tracker: fastTracker, enabled: fastScroll != nil))
            SearchHeader(tracker: tracker) {
                VStack(spacing: 0) {
                    if showsField { ScrollSearchBar(text: $text, focused: focused, prompt: prompt, identifier: identifier, submit: submit) }
                    controls()
                }
            }
            if let fastScroll {
                // Under the header, so the handle never covers the field or the choices under it.
                FastScrollerSpace(header: tracker) {
                    FastScroller(tracker: fastTracker, source: fastScroll, scroll: { target in
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { proxy.scrollTo(target ?? topID, anchor: .top) }
                    }, began: { [tracker] in
                        focused.wrappedValue = false
                        tracker.fastScrolling(true)
                    }, ended: { [tracker] in tracker.fastScrolling(false) })
                }
            }
            if showsField { panel().padding(.top, SearchFieldPlacement.height) }
        }
        }
        .onChange(of: focused.wrappedValue) { _, isFocused in tracker.focus(isFocused) }
    }
}

/// The fast scroller's track runs from under the header, at its full height, to the list's bottom.
private struct FastScrollerSpace<Scroller: View>: View {
    let header: SearchHeaderTracker
    @ViewBuilder let scroller: () -> Scroller
    var body: some View {
        scroller().padding(.top, header.height + 4).padding(.bottom, 8)
    }
}

/// iOS 18 reads where the list is, how long it is and how much of it shows from the scroll view.
private struct FastScrollGeometry: ViewModifier {
    let tracker: FastScrollTracker
    let enabled: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), enabled {
            content.onScrollGeometryChange(for: FastScrollMetrics.self) { geometry in
                FastScrollMetrics(offset: geometry.contentOffset.y + geometry.contentInsets.top,
                                  content: geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom,
                                  viewport: geometry.containerSize.height)
            } action: { [tracker] _, metrics in tracker.scrolled(offset: metrics.offset, content: metrics.content, viewport: metrics.viewport) }
            .modifier(FastScrollIndicators(tracker: tracker))
        } else if enabled {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [tracker] in tracker.viewport = $0 }
                .modifier(FastScrollIndicators(tracker: tracker))
        } else { content }
    }
}

/// iOS 17 follows the content's frame in the scroll view instead.
private struct FastScrollContentGeometry: ViewModifier {
    let tracker: FastScrollTracker
    let space: String
    let enabled: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content } else if enabled {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { [tracker] frame in
                tracker.scrolled(offset: -frame.minY, content: frame.height, viewport: tracker.viewport)
            }
        } else { content }
    }
}

private struct FastScrollMetrics: Equatable { var offset: CGFloat; var content: CGFloat; var viewport: CGFloat }

/// The handle is the indicator of a long list, so the system's own is hidden there.
private struct FastScrollIndicators: ViewModifier {
    let tracker: FastScrollTracker
    func body(content: Content) -> some View {
        content.scrollIndicators(tracker.long ? .hidden : .automatic, axes: .vertical)
    }
}

extension SearchScrollView where Controls == EmptyView {
    init(text: Binding<String>, focused: FocusState<Bool>.Binding, prompt: String, identifier: String, showsField: Bool = true,
         topID: AnyHashable = "search.top", fastScroll: FastScrollSource? = nil, submit: @escaping () -> Void = {}, @ViewBuilder panel: @escaping () -> Panel,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(text: text, focused: focused, prompt: prompt, identifier: identifier, showsField: showsField, topID: topID, fastScroll: fastScroll, submit: submit,
                  panel: panel, controls: { EmptyView() }, content: content)
    }
}

/// Only the header reads `shown` and `height` while drawing, so a scroll redraws nothing else, and
/// the header only when it hides or shows.
@Observable private final class SearchHeaderTracker {
    var shown = true
    var height: CGFloat = 0
    @ObservationIgnored private var focused = false
    @ObservationIgnored private var lastY: CGFloat?
    @ObservationIgnored private let visibility = ScrollSearchVisibility()
    /// While the fast scroller's handle is dragged the list moves by jumps, not by a finger on it.
    @ObservationIgnored private var jumping = false

    /// `y` is how far the list is scrolled from its top, the header's room included; `end` how far it
    /// can go, nil where unknown.
    func scrolled(to y: CGFloat, end: CGFloat?) {
        defer { lastY = y }
        guard let lastY else { return }
        if jumping {
            // Back at the very top the header shows again; elsewhere it stays out of the way.
            if y <= max(15, height), !shown { shown = true }
            return
        }
        // A bounce past the end springs back up on its own; that is not the person scrolling up.
        if let end, max(y, lastY) > end + 1 { return }
        if let show = visibility.update(oldY: lastY, newY: y, focused: focused, top: max(15, height)), show != shown { shown = show }
    }

    func focus(_ isFocused: Bool) {
        focused = isFocused
        if isFocused, !shown { shown = true }
    }

    /// Dragging the fast scroller's handle moves the list as scrolling it down does: the header
    /// goes out of the way, unless the list is at its top.
    func fastScrolling(_ active: Bool) {
        jumping = active
        if active, let lastY, lastY > max(15, height), shown { shown = false }
    }
}

/// iOS 18 reads the scroll position straight from the scroll view, with its end for bounces.
private struct SearchHeaderScrolling: ViewModifier {
    let tracker: SearchHeaderTracker
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: SearchHeaderScroll.self) { geometry in
                SearchHeaderScroll(y: geometry.contentOffset.y + geometry.contentInsets.top,
                                   end: geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom - geometry.containerSize.height)
            } action: { [tracker] _, scroll in tracker.scrolled(to: scroll.y, end: scroll.end) }
        } else { content }
    }
}

private struct SearchHeaderScroll: Equatable { var y: CGFloat; var end: CGFloat }

/// iOS 17 follows the top of the content instead.
private struct SearchHeaderAnchor: ViewModifier {
    let tracker: SearchHeaderTracker
    let space: String
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content } else {
            content.onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(space)).minY } action: { [tracker] minY in
                tracker.scrolled(to: -minY, end: nil)
            }
        }
    }
}

/// Only this space reads the header's height, so the content is not laid out again when it changes.
private struct SearchHeaderSpace: View {
    let tracker: SearchHeaderTracker
    var body: some View { Color.clear.frame(height: tracker.height) }
}

private struct SearchHeader<Header: View>: View {
    let tracker: SearchHeaderTracker
    @ViewBuilder let header: () -> Header
    var body: some View {
        let shown = tracker.shown
        header()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [tracker] in if tracker.height != $0 { tracker.height = $0 } }
            // Slides up under the bar and fades, so a hidden header never shows through it.
            .offset(y: shown ? 0 : -(tracker.height + 24))
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
            .animation(shown ? .spring(response: 0.35, dampingFraction: 0.86) : .easeInOut(duration: 0.28), value: shown)
    }
}

/// Saved's folder lists, in all three modes: the search field sits above the folders, out of sight
/// until the list is pulled down at its top, and scrolls away with them, as the system's search field
/// does. Every other list floats its field over the content instead (`SearchScrollView`).
struct TuckedSearchScrollView<Content: View, Panel: View>: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let prompt: String
    let identifier: String
    /// A list that cannot be searched shows its content alone.
    var showsField = true
    var submit: () -> Void = {}
    /// Shown under the field while it has focus, such as search history or suggestions.
    @ViewBuilder var panel: () -> Panel
    @ViewBuilder var content: () -> Content

    /// Read on every frame of a scroll, so kept out of SwiftUI's state: the content is not redrawn as it moves.
    @State private var tracker = SearchFieldTracker()
    private let space = "search.scroll"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if showsField {
                        SearchFieldFade(tracker: tracker, focused: focused.wrappedValue) {
                            ScrollSearchBar(text: $text, focused: focused, prompt: prompt, identifier: identifier, submit: submit)
                        }
                        .id(SearchScrollAnchor.field)
                    }
                    Color.clear.frame(height: 0).id(SearchScrollAnchor.content)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(space)).minY } action: { [tracker] in tracker.revealed = $0 }
                    VStack(spacing: 0) { content() }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [tracker] in tracker.contentHeight = $0; tuckAway(proxy) }
                    // Empty space under a short list, rather than a taller frame around it: a frame
                    // would stretch whatever in the content takes the height it is offered.
                    if showsField { SearchScrollFiller(tracker: tracker) }
                }
            }
            .coordinateSpace(name: space)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [tracker] in
                guard tracker.viewport != $0 else { return }
                tracker.viewport = $0
                tuckAway(proxy)
            }
            .modifier(SearchFieldSettling(tracker: tracker, enabled: showsField) { show in
                tracker.settled = true
                withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(show ? SearchScrollAnchor.field : SearchScrollAnchor.content, anchor: .top) }
            } interacted: { [tracker] in tracker.settled = true })
            .overlay(alignment: .top) {
                if showsField { panel().padding(.top, SearchFieldPlacement.height) }
            }
            .onAppear { tuckAway(proxy) }
            .onChange(of: focused.wrappedValue) { _, isFocused in
                guard isFocused, showsField else { return }
                tracker.settled = true
                withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(SearchScrollAnchor.field, anchor: .top) }
            }
        }
    }

    private func tuckAway(_ proxy: ScrollViewProxy) {
        guard showsField, SearchFieldPlacement.tucksAway(settled: tracker.settled, focused: focused.wrappedValue, text: text, revealed: tracker.revealed) else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { proxy.scrollTo(SearchScrollAnchor.content, anchor: .top) }
        // Once tucked away, it stays where the person leaves it.
        Task { @MainActor [tracker] in if tracker.revealed <= 0.5 { tracker.settled = true } }
    }
}

private enum SearchScrollAnchor: Hashable { case field, content }

/// Only the field itself reads `revealed` while drawing, so a scroll redraws the field alone.
@Observable private final class SearchFieldTracker {
    /// How much of the field shows above the content.
    var revealed: CGFloat = SearchFieldPlacement.height
    /// Set once the list has been used, so the field never tucks itself away under the person's finger.
    @ObservationIgnored var settled = false
    /// The list's visible height and its content's. A list shorter than the screen is padded out to
    /// it, so it can still scroll the field away. Kept here, read only by the filler under the list:
    /// a lazy list's height changes all through a scroll, and as the list view's own state it
    /// rebuilt every card on screen each time, stalling the scroll in every mode.
    var viewport: CGFloat = 0
    var contentHeight: CGFloat = 0
}

/// The empty space under a list shorter than the screen.
private struct SearchScrollFiller: View {
    let tracker: SearchFieldTracker
    var body: some View { Color.clear.frame(height: max(0, tracker.viewport - tracker.contentHeight)) }
}

/// The field fades as it slides under the bar, so a tucked-away field never shows through it.
private struct SearchFieldFade<Field: View>: View {
    let tracker: SearchFieldTracker
    let focused: Bool
    @ViewBuilder let field: () -> Field
    var body: some View {
        let opacity = focused ? 1 : SearchFieldPlacement.opacity(revealed: tracker.revealed)
        // Still reachable by VoiceOver, which scrolls it into view.
        field().opacity(opacity)
    }
}

/// After a scroll comes to rest near the top, the field shows fully or tucks away, never half.
private struct SearchFieldSettling: ViewModifier {
    let tracker: SearchFieldTracker
    let enabled: Bool
    let settle: (Bool) -> Void
    let interacted: () -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), enabled {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting { interacted() }
                if phase == .idle, let show = SearchFieldPlacement.settle(revealed: tracker.revealed) { settle(show) }
            }
        } else { content }
    }
}

/// Explore's Quick Jump in every mode, before the site menu: back to the top, or straight to a page
/// the way the website's own pager goes there. A website that pages its list by a cursor says so.
struct ExploreJumpMenu: View {
    let jump: PageJump
    /// The page the list starts on.
    let firstPage: Int
    let identifier: String
    let top: () -> Void
    let choosePage: () -> Void
    let first: () -> Void

    var body: some View {
        Menu {
            Button(L10n.text("Jump to Top"), systemImage: "arrow.up.to.line", action: top)
            if jump.isAvailable {
                Button(L10n.text("Go to Page…"), systemImage: "number", action: choosePage)
                    .accessibilityIdentifier(identifier + ".page")
                if firstPage > 1 {
                    Button(L10n.text("First Page"), systemImage: "arrow.uturn.backward", action: first)
                        .accessibilityIdentifier(identifier + ".first")
                }
            } else {
                Button {} label: {
                    Text(L10n.text("Go to Page…"))
                    Text(L10n.text("This website doesn't number the pages of this list."))
                }.disabled(true)
            }
        } label: { Image(systemName: "arrow.up.arrow.down") }
        .frame(height: 32)
        .accessibilityLabel(L10n.text("Quick Jump"))
        .accessibilityIdentifier(identifier)
    }
}

/// Above a list opened past its first page: the page it starts on, and the way back.
struct ExplorePageHeader: View {
    let page: Int
    let identifier: String
    let previous: () -> Void
    let first: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: previous) { Label(L10n.text("Previous Page"), systemImage: "chevron.backward").labelStyle(.iconOnly).frame(width: 40, height: 40) }
                .accessibilityIdentifier(identifier + ".previous")
            Spacer(minLength: 0)
            Text(L10n.text("Page %@", page.formatted())).font(.subheadline.weight(.semibold)).monospacedDigit()
                .accessibilityIdentifier(identifier)
            Spacer(minLength: 0)
            Button(L10n.text("First Page"), action: first).font(.subheadline)
                .padding(.horizontal, 12).frame(minHeight: 40)
                .accessibilityIdentifier(identifier + ".first")
        }
        .padding(.horizontal, 4)
        .background(.quaternary.opacity(0.5), in: Capsule())
    }
}

extension View {
    /// Asks which page to go to, as the reader asks.
    func pageJumpPrompt(isPresented: Binding<Bool>, jump: PageJump, suggested: Int, go: @escaping (Int) -> Void) -> some View {
        modifier(PageJumpPrompt(isPresented: isPresented, jump: jump, suggested: suggested, go: go))
    }
}

private struct PageJumpPrompt: ViewModifier {
    @Binding var isPresented: Bool
    let jump: PageJump
    let suggested: Int
    let go: (Int) -> Void
    @State private var text = ""
    /// Shown only once the field holds the suggested page, which an alert reads as it opens.
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .alert(L10n.text("Go to Page"), isPresented: Binding(get: { shown }, set: { shown = $0; if !$0 { isPresented = false } })) {
                TextField(L10n.text("Page Number"), text: $text).keyboardType(.numberPad)
                    .accessibilityIdentifier("pageJump.field")
                Button(L10n.text("Go")) {
                    if let typed = Int(text.trimmingCharacters(in: .whitespaces)), let page = jump.page(typed) { go(page) }
                }.accessibilityIdentifier("pageJump.go")
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(jump.lastPage.map { L10n.text("Enter a page from 1 to %@.", $0.formatted()) } ?? L10n.text("Enter a page number."))
            }
            .onChange(of: isPresented) { _, asked in
                if asked { text = String(jump.page(suggested) ?? 1) }
                shown = asked
            }
    }
}

/// Shared by library and Explore so scrolling and search appearance stay consistent.
struct ScrollSearchBar: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let prompt: String
    let identifier: String
    var submit: () -> Void = {}
    /// Grows with the text size, to a point: past it the field would no longer fit the bar it scrolls under.
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 16
    var body: some View {
        let size = min(fontSize, 28)
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: size, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $text)
                .font(.system(size: size)).textFieldStyle(.plain)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .focused(focused).submitLabel(.search).onSubmit(submit)
                .focusesOnSearchCommand(focused)
                .accessibilityIdentifier(identifier)
            Button {
                if text.isEmpty { focused.wrappedValue = false } else { text = "" }
            } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 32, height: 40).contentShape(Rectangle()) }
                .buttonStyle(.plain).opacity((focused.wrappedValue || !text.isEmpty) ? 1 : 0)
                .accessibilityLabel(L10n.text("Clear Search"))
                // Invisible until there is something to clear, and then only for VoiceOver too.
                .accessibilityHidden(!(focused.wrappedValue || !text.isEmpty))
        }
        .padding(.horizontal, 14).frame(minHeight: 44).glassCapsule(isInteractive: true)
        .padding(.horizontal, 16).padding(.vertical, 6)
    }
}

/// Saved items of one month, in the order the list shows them.
struct SavedMonth<ItemID: Hashable>: Identifiable {
    /// The month as `yyyy-MM`.
    let id: String
    var ids: [ItemID]
    var firstID: ItemID { ids[0] }
    var count: Int { ids.count }
    var title: String {
        let parts = id.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]) else { return L10n.text("No Date") }
        return L10n.text("%@-%@", String(describing: parts[0]), String(describing: month))
    }
    /// Each item with its month, in the order the list shows them.
    static func make(items: [(id: ItemID, month: String)]) -> [Self] {
        var destinations: [Self] = []
        var positions: [String: Int] = [:]
        for item in items {
            if let index = positions[item.month] { destinations[index].ids.append(item.id) }
            else {
                positions[item.month] = destinations.count
                destinations.append(Self(id: item.month, ids: [item.id]))
            }
        }
        return destinations
    }
}

typealias WorkMonthDestination = SavedMonth<Int64>
extension SavedMonth where ItemID == Int64 {
    var firstGalleryID: Int64 { firstID }
    static func make(_ works: [Work]) -> [Self] { make(items: works.map { ($0.galleryId, String($0.bookmarkedAt.prefix(7))) }) }
}

/// Items saved one right after another, as favorites brought in from a website or an import are:
/// each was saved within a minute of the one before, and there are at least a few of them.
struct SavedRun<ItemID: Hashable>: Identifiable {
    var id: Date { start }
    let start: Date
    let end: Date
    /// In the order the list shows them.
    let ids: [ItemID]
    var firstID: ItemID { ids[0] }

    static var gap: TimeInterval { 60 }
    static var minimum: Int { 5 }

    /// Each item with when it was saved, in the order the list shows them; newest run first.
    static func make(items: [(id: ItemID, date: Date?)], gap: TimeInterval = gap, minimum: Int = minimum) -> [Self] {
        let dated = items.compactMap { item in item.date.map { (id: item.id, date: $0) } }.sorted { $0.date < $1.date }
        var groups: [[(id: ItemID, date: Date)]] = []
        for item in dated {
            if let last = groups.last?.last, item.date.timeIntervalSince(last.date) <= gap { groups[groups.count - 1].append(item) }
            else { groups.append([item]) }
        }
        var order: [ItemID: Int] = [:]
        for (index, item) in items.enumerated() where order[item.id] == nil { order[item.id] = index }
        return groups.filter { $0.count >= minimum }.reversed().map { group in
            Self(start: group[0].date, end: group[group.count - 1].date,
                 ids: group.map(\.id).sorted { order[$0, default: .max] < order[$1, default: .max] })
        }
    }

    /// Whether this is the favorites a website brought in when its sync was set up.
    func broughtIn(at times: [Date]) -> Bool {
        times.contains { $0 >= start.addingTimeInterval(-Self.gap) && $0 <= end.addingTimeInterval(Self.gap) }
    }
}

typealias WorkSaveBatch = SavedRun<Int64>
extension SavedRun where ItemID == Int64 {
    var firstGalleryID: Int64 { firstID }
    static func make(_ works: [Work], gap: TimeInterval = gap, minimum: Int = minimum) -> [Self] {
        let parser = ISO8601DateFormatter()
        return make(items: works.map { ($0.galleryId, parser.date(from: $0.bookmarkedAt)) }, gap: gap, minimum: minimum)
    }
}

/// Saved items by when they were saved: runs saved together, and months. A row jumps to its first
/// item; its select button picks all of them, to move or delete together.
struct SavedDateView<ItemID: Hashable>: View {
    @Environment(\.dismiss) private var dismiss
    let months: [SavedMonth<ItemID>]
    let runs: [SavedRun<ItemID>]
    let broughtIn: [Date]
    /// Starts each row's accessibility identifier, such as `works`.
    let identifier: String
    /// Images are named as such; works otherwise.
    var images = false
    let jump: (ItemID) -> Void
    let select: ([ItemID]) -> Void

    var body: some View {
        NavigationStack {
            List {
                if !runs.isEmpty {
                    Section {
                        ForEach(runs) { run in
                            row(title: run.start.formatted(.dateTime.locale(Locale(identifier: L10n.language)).year().month().day().hour().minute()),
                                subtitle: run.broughtIn(at: broughtIn) ? L10n.text("Brought in from website favorites") : nil,
                                count: run.ids.count, first: run.firstID, ids: run.ids,
                                identifier: "\(identifier).batch.\(Int(run.start.timeIntervalSince1970))")
                        }
                    } header: {
                        Text(L10n.text("Saved Together"))
                    } footer: {
                        Text(L10n.text(images ? "Images saved within a minute of each other, such as website favorites brought in or an import. Select them to move or delete them together." : "Works saved within a minute of each other, such as website favorites brought in or an import. Select them to move or delete them together."))
                    }
                }
                Section(L10n.text("By Month")) {
                    ForEach(months) { month in
                        row(title: month.title, subtitle: nil, count: month.count, first: month.firstID, ids: month.ids,
                            identifier: "\(identifier).month.\(month.id)")
                    }
                }
            }
            .navigationTitle(L10n.text("Browse by Saved Date")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Close")) { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }

    private func row(title: String, subtitle: String?, count: Int, first: ItemID, ids: [ItemID], identifier: String) -> some View {
        HStack(spacing: 12) {
            Button { jump(first) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).foregroundStyle(.primary)
                        if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Text(L10n.text("%@ items", String(describing: count))).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier(identifier)
            Button { select(ids) } label: { Image(systemName: "checkmark.circle").font(.title3) }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.text(images ? "Select These Images" : "Select These Works"))
                .accessibilityIdentifier(identifier + ".select")
        }
    }
}

/// One bounded, scrollable suggestion surface for both search modes.
extension View {
    func searchResultsPanel(height: CGFloat) -> some View {
        frame(height: height)
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.06)))
            .padding(.horizontal, 16)
            .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
            .accessibilityIdentifier("search.suggestions")
    }
}


