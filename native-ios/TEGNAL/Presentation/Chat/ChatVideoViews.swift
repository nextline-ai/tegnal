import SwiftUI

// Video mode inside the chats (`docs/features/chatbots.md` §11.2): the `videos` tool's cards and a video exercise's
// references are video mode's own cards, found by video mode's search, and a card plays in video mode's own player, lent to
// the chat for as long as it shows. Video mode is usable while Safe Mode is off and a video website is connected
// (`AppEnvironment.chatVideoUsable`); otherwise these places say so quietly.

@MainActor
enum ChatVideoSupport {
    /// Video mode's reader, picked as video mode picks it (its made-up videos under `--video-ui-test`).
    static var source: any VideoProviding {
        #if DEBUG
        if VideoUITestSupport.enabled { return VideoUITestSupport.source }
        #endif
        return VideoSources.current
    }

    /// The reader while video mode can be used now, else nil.
    static func source(usable: Bool) -> (any VideoProviding)? { usable ? source : nil }

    static let limit = 12

    /// The first page of video mode's search for `query`, the website's own order (Featured), at most `limit` videos. Nothing
    /// is recorded in video mode's search history.
    static func search(_ query: String, source: any VideoProviding) async throws -> [VideoItem] {
        Array(try await source.feed(VideoFeedRequest(scope: .search(query), sort: .featured), page: 1).items.prefix(limit))
    }

    /// What a failed search says, in video mode's own words.
    static func message(_ error: Error) -> String {
        let video = error as? VideoError ?? ((error as? URLError) != nil ? .blocked : .unreadable)
        return VideoText.message(video).title
    }

    /// Plays a video in video mode's player, borrowed by the chat: video mode stops drawing it until `giveBack`.
    static func play(_ item: VideoItem, source: any VideoProviding) {
        let playback = VideoPlayback.shared
        playback.source = source
        playback.host = .borrowed
        playback.open(item)
    }

    /// The chat's player closed: the video stops and the player goes back to video mode, put away.
    static func giveBack() {
        let playback = VideoPlayback.shared
        guard playback.host == .borrowed else { return }
        playback.close()
        playback.stage = .hidden
        playback.host = .videoMode
    }
}

/// The quiet line where videos would be when video mode cannot be used now (Safe Mode, or no video website).
struct ChatVideoUnavailable: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(L10n.text("chat.videos.unavailable"), systemImage: "play.slash").font(.footnote).foregroundStyle(.secondary)
            Text(L10n.text("chat.videos.unavailableHint")).font(.caption).foregroundStyle(.tertiary).padding(.leading, 26)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.videos.unavailable")
    }
}

/// A video search as a quiet chip, where an image exercise shows its tags.
struct ChatQueryChip: View {
    let query: String
    var body: some View {
        Label(query, systemImage: "magnifyingglass")
            .font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            .accessibilityLabel(L10n.text("chat.videos.search", query))
    }
}

/// One of video mode's cards as a button that plays it.
struct ChatVideoCard: View {
    let item: VideoItem
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VideoCard(item: item, previews: false, showsSaved: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("chat.videos.item", item.title))
        .accessibilityIdentifier("chat.video.card")
    }
}

// MARK: - videos

/// The `videos` tool: a few of video mode's cards for the search, inside the conversation. A card plays in video mode's player.
struct ChatVideosStrip: View {
    let videos: ChatVideos
    let chat: ChatStore
    let tint: Color
    @Environment(AppEnvironment.self) private var env
    @State private var items: [VideoItem] = []
    @State private var failure: String?
    @State private var loaded = false
    @State private var playing: VideoItem?
    @ScaledMetric(relativeTo: .body) private var cardWidth = 200.0

    var body: some View {
        let usable = env.chatVideoUsable
        VStack(alignment: .leading, spacing: 8) {
            if !videos.caption.isEmpty {
                Label(videos.caption, systemImage: "play.rectangle.on.rectangle").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            if !usable {
                ChatVideoUnavailable()
            } else if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: cardWidth * 9 / 16 + 40)
            } else if items.isEmpty {
                Text(failure ?? L10n.text("chat.videos.none")).font(.footnote).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(items) { item in
                            ChatVideoCard(item: item) { playing = item }.frame(width: cardWidth)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.videos")
        .task(id: "\(videos.query)|\(usable)") {
            guard usable else { return }
            loaded = false
            do { items = try await ChatVideoSupport.search(videos.query, source: ChatVideoSupport.source); failure = nil } catch {
                guard !(error is CancellationError) else { return }
                items = []; failure = ChatVideoSupport.message(error)
            }
            loaded = true
        }
        .appFullScreenCover(item: $playing) { item in ChatVideoPlayer(item: item, run: nil, chat: chat, tint: tint) }
    }
}

// MARK: - The player

/// Video mode's player over the chat. Pulling it down (or anything that would make it small) closes it, and the video stops.
/// While an exercise runs, its small pill sits on top as over the picture viewer (§9.3): the clock keeps going, and Done or
/// Skip there ends the exercise and closes the player.
struct ChatVideoPlayer: View {
    let item: VideoItem
    let run: ChatExerciseRun?
    let chat: ChatStore
    let tint: Color
    @Environment(\.dismiss) private var dismiss
    private var playback: VideoPlayback { .shared }

    var body: some View {
        ZStack(alignment: .top) {
            // Clear: the player is a sheet over the conversation, which shows behind it while it is pulled down.
            VideoPlayerOverlay()
            if let run, chat.run === run {
                ChatExercisePill(run: run, chat: chat, tint: tint, centered: true,
                                 top: VideoPlayerOverlay.sheetGap + VideoPlayerOverlay.grabberBand + 10)
            }
        }
        .onAppear { ChatVideoSupport.play(item, source: run?.videoSource ?? ChatVideoSupport.source) }
        .onChange(of: playback.stage) { _, stage in if stage != .full { dismiss() } }
        // The exercise ended (Done or Skip on the pill): the player goes with it.
        .onChange(of: chat.run?.toolID) { _, now in if let run, now != run.toolID { dismiss() } }
        .onDisappear { ChatVideoSupport.giveBack() }
        .presentationBackground(.clear)
        .accessibilityIdentifier("chat.video.player")
    }
}
