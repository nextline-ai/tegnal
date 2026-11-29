import SwiftUI

/// The Tags tab in video mode, laid out as the other libraries lay theirs out: who is followed, the
/// tags, categories and searches kept, and past searches, each a tap from its list.
struct VideoTagsView: View {
    @Environment(\.videoSource) private var source
    @State private var editMode = EditMode.inactive
    @State private var name = ""
    @State private var kind = VideoTopic.Kind.tag
    @State private var trending: [String] = []
    @State private var confirmClear = false
    private var store: VideoStore { .shared }
    private var router: VideoRouter { .shared }

    var body: some View {
        List {
            Section {
                NavigationLink(value: VideoRoute.categories) { Label(L10n.text("All Categories"), systemImage: "square.grid.2x2") }
                    .accessibilityIdentifier("video.tags.categories")
            }
            Section {
                if store.follows.isEmpty { empty }
                ForEach(store.follows.prefix(6)) { VideoFollowRow(person: $0) }
                    .onDelete { offsets in for person in offsets.map({ store.follows[$0] }) { store.toggleFollow(person) } }
                if store.follows.count > 6 { NavigationLink(value: VideoRoute.following) { Text(L10n.text("Show More")) } }
            } header: { header("Following", count: store.follows.count) }
            topics(.tag, title: "Tags", symbol: "number")
            topics(.category, title: "Categories", symbol: "square.grid.2x2")
            topics(.search, title: "Saved Searches", symbol: "magnifyingglass")
            Section {
                if store.searches.isEmpty { empty }
                ForEach(store.searches.prefix(8), id: \.self) { query in
                    HStack(spacing: 10) {
                        row(query, symbol: "clock", route: VideoRouter.route(search: query))
                        Button { store.toggle(VideoTopic(kind: .search, name: query)) } label: {
                            Image(systemName: store.isSaved(VideoTopic(kind: .search, name: query)) ? "star.fill" : "star")
                                .foregroundStyle(.yellow).frame(width: 32, height: 36)
                        }.buttonStyle(.borderless).accessibilityLabel(L10n.text("Saved Searches"))
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { store.removeSearch(query) } label: { Image(systemName: "trash") }.accessibilityLabel(L10n.text("Delete"))
                    }
                }
            } header: {
                HStack {
                    Text(L10n.text("Search History"))
                    Text(String(store.searches.count)).foregroundStyle(.secondary)
                    Spacer()
                    Button { confirmClear = true } label: { Image(systemName: "trash") }
                        .disabled(store.searches.isEmpty).accessibilityLabel(L10n.text("Clear History"))
                }
            }
            if !trending.isEmpty {
                Section(L10n.text("Trending Searches")) {
                    ForEach(trending.prefix(8), id: \.self) { row($0, symbol: "chart.line.uptrend.xyaxis", route: VideoRouter.route(search: $0)) }
                }
            }
            Section {
                Picker(L10n.text("Type"), selection: $kind) {
                    Text(L10n.text("Tags")).tag(VideoTopic.Kind.tag)
                    Text(L10n.text("Saved Searches")).tag(VideoTopic.Kind.search)
                }
                HStack {
                    TextField(L10n.text("Tag name"), text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("video.savedName").onSubmit(add)
                    Button(L10n.text("Add"), action: add).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("video.saveTag")
                }
            } header: { Text(L10n.text("video.saveTagHeader")) } footer: { Text(L10n.text("video.saveTagFooter")) }
        }
        .listStyle(.insetGrouped)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { AppToolbarActions { CollectionsEditButton(editMode: $editMode); VideoSiteMenu(compact: true) } } }
        .environment(\.editMode, $editMode)
        .alert(L10n.text("Clear History?"), isPresented: $confirmClear) {
            Button(L10n.text("Clear History"), role: .destructive) { store.clearSearches() }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { Text(L10n.text("Search history will be deleted. Saved searches will be kept.")) }
        .task { if trending.isEmpty { trending = (try? await source.trending()) ?? [] } }
        .videoMiniClearance()
        .accessibilityIdentifier("video.tags")
    }

    private var empty: some View { Text(L10n.text("Nothing Saved Yet")).foregroundStyle(.secondary) }

    private func header(_ title: String, count: Int) -> some View {
        HStack {
            Text(L10n.text(title))
            Text(String(count)).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func topics(_ kind: VideoTopic.Kind, title: String, symbol: String) -> some View {
        let listed = store.topics(kind)
        return Section {
            if listed.isEmpty { empty }
            ForEach(listed) { topic in
                row(topic.name, symbol: symbol, route: Self.route(topic))
                    .contextMenu { Button(L10n.text("Remove"), role: .destructive) { store.remove(topic) } }
            }
            .onDelete { offsets in for topic in offsets.map({ listed[$0] }) { store.remove(topic) } }
            .onMove { store.moveTopics(kind, from: $0, to: $1) }
        } header: { header(title, count: listed.count) }
    }

    static func route(_ topic: VideoTopic) -> VideoRoute {
        switch topic.kind {
        case .category: VideoRouter.route(VideoCategory(id: topic.ref, name: topic.name))
        case .tag, .search: VideoRouter.route(search: topic.name)
        }
    }

    private func row(_ title: String, symbol: String, route: VideoRoute) -> some View {
        Button { router.tags.append(route) } label: {
            HStack {
                Label(title, systemImage: symbol).foregroundStyle(.primary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("video.tags.row")
    }

    private func add() {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let topic = VideoTopic(kind: kind, name: text)
        if !store.isSaved(topic) { store.toggle(topic) }
        name = ""
    }
}

/// A followed performer or channel as a list row.
struct VideoFollowRow: View {
    let person: VideoPerson
    var body: some View {
        NavigationLink(value: VideoRouter.route(person)) {
            HStack(spacing: 12) {
                VideoAvatar(person: person, size: 30)
                Text(person.name).foregroundStyle(.primary).lineLimit(1)
                if person.verified { Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(.blue) }
                Spacer(minLength: 4)
                Text(VideoText.title(person.kind)).font(.subheadline).foregroundStyle(.secondary)
            }.frame(minHeight: 36)
        }
        .accessibilityIdentifier("video.follow.\(person.slug)")
    }
}

/// Everyone followed.
struct VideoFollowingView: View {
    private var store: VideoStore { .shared }
    var body: some View {
        List {
            ForEach(store.follows) { VideoFollowRow(person: $0) }
                .onDelete { offsets in for person in offsets.map({ store.follows[$0] }) { store.toggleFollow(person) } }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.text("Following")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
        .videoMiniClearance()
    }
}

struct VideoCategoriesView: View {
    var body: some View {
        ScrollView { VideoCategoryGrid().padding(.vertical, 8) }
            .navigationTitle(L10n.text("Categories"))
            .navigationBarTitleDisplayMode(.inline)
            .videoMiniClearance()
    }
}

/// Every category as a picture tile.
struct VideoCategoryGrid: View {
    @Environment(\.videoSource) private var source
    @State private var categories: [VideoCategory] = []
    @State private var failure: VideoError?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let failure, categories.isEmpty {
                VideoFailureView(error: failure) { self.failure = nil; attempt += 1 }.padding(.top, 40)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 14) {
                    if categories.isEmpty {
                        ForEach(0..<12, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(uiColor: .secondarySystemFill))
                                .aspectRatio(16 / 10, contentMode: .fit).videoShimmer()
                        }
                    } else {
                        ForEach(categories) { category in
                            NavigationLink(value: VideoRouter.route(category)) {
                                tile(category)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("video.category.\(category.id)")
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .task(id: attempt) {
            guard categories.isEmpty else { return }
            do { categories = try await source.categories() }
            catch { failure = error as? VideoError ?? .blocked }
        }
    }

    private func tile(_ category: VideoCategory) -> some View {
        Color(uiColor: .secondarySystemFill)
            .aspectRatio(16 / 10, contentMode: .fit)
            .overlay { VideoRemoteImage(url: category.imageURL, symbol: "square.grid.2x2") }
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(category.name).font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                    if let count = category.count {
                        Text(L10n.text("%@ videos", VideoText.compact(count))).font(.caption2).foregroundStyle(.white.opacity(0.75))
                    }
                }.padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contextMenu {
                let topic = VideoTopic(kind: .category, name: category.name, ref: category.id)
                Button(L10n.text(VideoStore.shared.isSaved(topic) ? "Remove Saved Tag" : "Save Tag"), systemImage: VideoStore.shared.isSaved(topic) ? "star.slash" : "star") { VideoStore.shared.toggle(topic) }
            }
    }
}
