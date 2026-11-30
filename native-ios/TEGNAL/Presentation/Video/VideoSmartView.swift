import SwiftUI

/// Smart in video mode: more of who and what the person keeps watching, picked on this device from
/// what they watched, and what is popular until there is something to go by.
struct VideoSmartView: View {
    let explore: () -> Void
    @Environment(\.videoSource) private var source
    @State private var loader = VideoFeedLoader()
    @State private var chosen: String?
    @State private var managing = false
    private var store: VideoStore { .shared }
    private var router: VideoRouter { .shared }

    /// The strongest few of each kind, so one habit never crowds out the rest.
    private var picks: [VideoInterest] {
        var chosen: [VideoInterest] = []
        for kind in [VideoInterest.Kind.person, .category, .tag] {
            let ofKind: [VideoInterest] = store.interests.filter { $0.kind == kind }
            chosen.append(contentsOf: ofKind.prefix(4))
        }
        return chosen.sorted { (a: VideoInterest, b: VideoInterest) -> Bool in
            if a.weight == b.weight { return a.id < b.id }
            return a.weight > b.weight
        }
    }
    private var current: VideoInterest? { let picks = picks; return picks.first { $0.id == chosen } ?? picks.first }
    private var request: VideoFeedRequest { current.flatMap(Self.request) ?? VideoFeedRequest(scope: .browse, sort: .hot) }
    /// Videos already seen to the end are left out.
    private var seen: Set<String> { Set(store.history.filter(\.finished).map(\.id)) }

    static func request(_ interest: VideoInterest) -> VideoFeedRequest? {
        switch interest.kind {
        case .person:
            guard let person = interest.payload.flatMap({ try? JSONDecoder().decode(VideoPerson.self, from: $0) }) else { return nil }
            return VideoFeedRequest(scope: .person(person), sort: .mostViewed)
        case .category:
            guard let category = interest.payload.flatMap({ try? JSONDecoder().decode(VideoCategory.self, from: $0) }) else { return nil }
            return VideoFeedRequest(scope: .category(category), sort: .hot)
        case .tag:
            return VideoFeedRequest(scope: .search(interest.name), sort: .featured)
        }
    }

    var body: some View {
        let request = request
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Recap, as the other modes' Smart tabs open it.
                RecapEntryCard(mode: .comics, video: true).padding(.horizontal, 20).padding(.bottom, 20)
                if picks.isEmpty { gettingStarted.padding(.horizontal, 20).padding(.bottom, 28) }
                else { steering.padding(.bottom, 24) }
                heading(request).padding(.horizontal, 20).padding(.bottom, 4)
                VideoFeedGrid(loader: loader, openUploader: { router.open($0) }, hidden: seen, retry: { Task { await loader.load(request, source: source) } })
                    .padding(.horizontal, 16)
            }
            .padding(.top, 16).padding(.bottom, 28)
            .frame(maxWidth: 960).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .tint(TastePresentation.accent)
        .refreshable { await loader.load(request, source: source, keeps: true) }
        .task(id: request) {
            if loader.request == request, loader.phase == .loaded { return }
            await loader.load(request, source: source)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                AppToolbarActions {
                    Button { managing = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel(L10n.text("Settings")).accessibilityIdentifier("video.smart.settings")
                    VideoSiteMenu(compact: true)
                }
            }
        }
        .appSheet(isPresented: $managing) { VideoInterestsView() }
        .videoMiniClearance()
        .accessibilityIdentifier("video.smart")
    }

    private var gettingStarted: some View {
        TasteSurface {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.text("video.smart.start")).font(.title3.bold())
                Text(L10n.text("video.smart.learns")).font(.subheadline).foregroundStyle(.secondary)
                Button(action: explore) { Text(L10n.text("Explore Videos")).frame(maxWidth: .infinity).padding(.vertical, 6) }
                    .buttonStyle(.borderedProminent).tint(TastePresentation.accent).accessibilityIdentifier("video.smart.explore")
            }
        }
    }

    /// The habits to choose between, strongest first.
    private var steering: some View {
        let current = current
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(picks) { interest in
                    let selected = interest.id == current?.id
                    Button { chosen = interest.id } label: {
                        Label(interest.name, systemImage: Self.symbol(interest.kind)).font(.subheadline.weight(.medium)).lineLimit(1)
                            .padding(.horizontal, 12).frame(minHeight: 40)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(selected ? AnyShapeStyle(TastePresentation.accent) : AnyShapeStyle(.quaternary.opacity(0.5)), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("video.smart.pick")
                }
            }.padding(.horizontal, 20)
        }
        .sensoryFeedback(.selection, trigger: chosen)
    }

    private func heading(_ request: VideoFeedRequest) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(current?.name ?? L10n.text("Popular now")).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                Text(current.map { Self.reason($0.kind) } ?? L10n.text("video.smart.popular"))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let current {
                // The whole list, with its own order and filters.
                Button { router.smart.append(.feed(title: current.name, request: request)) } label: {
                    Image(systemName: "chevron.right").font(.subheadline.weight(.medium)).frame(width: 40, height: 40)
                        .background(.quaternary.opacity(0.5), in: Circle())
                }
                .accessibilityLabel(L10n.text("See All")).accessibilityIdentifier("video.smart.all")
            }
        }
    }

    static func symbol(_ kind: VideoInterest.Kind) -> String {
        switch kind {
        case .person: "person"
        case .category: "square.grid.2x2"
        case .tag: "number"
        }
    }

    static func reason(_ kind: VideoInterest.Kind) -> String {
        switch kind {
        case .person: L10n.text("video.smart.reason.person")
        case .category: L10n.text("video.smart.reason.category")
        case .tag: L10n.text("video.smart.reason.tag")
        }
    }
}

/// What Smart has learned, to look over and remove.
struct VideoInterestsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingClear = false
    private var store: VideoStore { .shared }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    if store.interests.isEmpty { Text(L10n.text("Nothing Saved Yet")).foregroundStyle(.secondary) }
                    ForEach(store.interests.prefix(60)) { interest in
                        Label(interest.name, systemImage: VideoSmartView.symbol(interest.kind))
                    }
                    .onDelete { offsets in for interest in offsets.map({ store.interests[$0] }) { store.remove(interest) } }
                } header: { Text(L10n.text("video.smart.learned")) } footer: { Text(L10n.text("video.smart.learnedFooter")) }
                Section {
                    Button(L10n.text("video.smart.clear"), role: .destructive) { confirmingClear = true }.disabled(store.interests.isEmpty)
                }
            }
            .navigationTitle(L10n.text("Smart")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
            .confirmationDialog(L10n.text("video.smart.clear"), isPresented: $confirmingClear, titleVisibility: .visible) {
                Button(L10n.text("video.smart.clear"), role: .destructive) { store.clearInterests() }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
