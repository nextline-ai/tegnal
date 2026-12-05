import AVFoundation
import AVKit
import Network
import Observation
import UIKit

/// Video mode's own choices, kept on this device.
enum VideoPreferences {
    enum Previews: String, CaseIterable, Identifiable {
        case always, wifi, never
        var id: String { rawValue }
    }
    private static var defaults: UserDefaults { ContentPreferences.defaults }

    /// What video mode's Reset Settings to Defaults clears: its playback, list and title options.
    static let resetKeys = ["video.previews", "video.quality", "video.autoplayNext", "video.skip", "video.pip", keepsControlsKey,
                            VideoCardAction.doubleTapKey, VideoCardAction.holdKey, "video.showsRecentInSaved", "video.download.quality",
                            "video.download.wifi", FeedTitleTranslation.videoKey, FeedTitleTranslation.videoLanguageKey]

    /// Videos start without sound until the person turns it on; the choice is then remembered.
    static var muted: Bool {
        get { defaults.object(forKey: "video.muted") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "video.muted") }
    }
    static var previews: Previews {
        get { Previews(rawValue: defaults.string(forKey: "video.previews") ?? "") ?? .always }
        set { defaults.set(newValue.rawValue, forKey: "video.previews") }
    }
    /// The tallest picture to play, or 0 to choose by the connection.
    static var quality: Int {
        get { defaults.integer(forKey: "video.quality") }
        set { defaults.set(newValue, forKey: "video.quality") }
    }
    /// The player's controls stay on screen while a video plays, for Voice Control and anyone who needs longer to reach them.
    static let keepsControlsKey = "video.keepsControls"
    static var keepsControls: Bool {
        get { defaults.bool(forKey: keepsControlsKey) }
        set { defaults.set(newValue, forKey: keepsControlsKey) }
    }
    static var autoplaysNext: Bool {
        get { defaults.object(forKey: "video.autoplayNext") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "video.autoplayNext") }
    }
    static var skipSeconds: Int {
        get { let value = defaults.integer(forKey: "video.skip"); return value > 0 ? value : 10 }
        set { defaults.set(newValue, forKey: "video.skip") }
    }
    /// Keeps playing in a small window when the app is left.
    static var pictureInPicture: Bool {
        get { defaults.object(forKey: "video.pip") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "video.pip") }
    }
}

/// The connection's kind, for choosing a picture size and whether previews play.
final class VideoNetwork: @unchecked Sendable {
    static let shared = VideoNetwork()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var expensive = false
    private var constrained = false
    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.withLock { self.expensive = path.isExpensive; self.constrained = path.isConstrained }
        }
        monitor.start(queue: DispatchQueue(label: "work.nextline.tegnal.video.network", qos: .utility))
    }
    /// Mobile data or a personal hotspot.
    var isExpensive: Bool { lock.withLock { expensive } }
    /// Low Data Mode.
    var isConstrained: Bool { lock.withLock { constrained } }
}

/// The moments of a video that are watched again the most, from the website's own counts.
enum VideoHeat {
    /// Where the peaks start, in seconds: the tops that stand clear of the video's usual level, at least `spacing` apart.
    static func peaks(_ heat: [Double], interval: Int, spacing: Int = 30, limit: Int = 8) -> [Double] {
        guard heat.count >= 6, interval > 0 else { return [] }
        // A little smoothing, so one noisy stretch is not a peak.
        let smooth = heat.indices.map { index -> Double in
            let window = heat[max(0, index - 1)...min(heat.count - 1, index + 1)]
            return window.reduce(0, +) / Double(window.count)
        }
        let mean = smooth.reduce(0, +) / Double(smooth.count)
        let deviation = (smooth.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(smooth.count)).squareRoot()
        let floor = mean + deviation * 0.5
        var tops: [(index: Int, value: Double)] = []
        for index in 2..<(smooth.count - 1) where smooth[index] >= floor && smooth[index] >= smooth[index - 1] && smooth[index] > smooth[index + 1] {
            tops.append((index, smooth[index]))
        }
        var chosen: [Int] = []
        for top in tops.sorted(by: { $0.value > $1.value }) where chosen.count < limit {
            if chosen.allSatisfy({ abs($0 - top.index) * interval >= spacing }) { chosen.append(top.index) }
        }
        return chosen.sorted().map { Double($0 * interval) }
    }
}

/// Where the playing video is. Kept apart from `VideoPlayback` so only the seek bar redraws four times a second.
@MainActor @Observable
final class VideoClock {
    var time = 0.0
    var duration = 0.0
    var buffered = 0.0
    var fraction: Double { duration > 0 ? min(1, max(0, time / duration)) : 0 }
}

/// The one video playing in video mode: what it is, how far along, and where on screen it is shown.
/// It outlives the screens that show it, so a video carries on from the full player to the small one
/// and to the system's floating window.
@MainActor @Observable
final class VideoPlayback: NSObject {
    static let shared = VideoPlayback()

    enum Phase: Equatable { case idle, loading, ready, failed(VideoError) }
    /// `full` covers the screen, `mini` is the bar above the tabs.
    enum Stage: Equatable { case hidden, full, mini }

    @ObservationIgnored let player = AVPlayer()
    let clock = VideoClock()
    @ObservationIgnored private(set) lazy var surface = VideoSurfaceView(player: player)
    @ObservationIgnored var source: any VideoProviding = TubeClient.shared
    @ObservationIgnored var store: VideoStore = .shared

    private(set) var item: VideoItem?
    private(set) var detail: VideoDetail?
    private(set) var phase: Phase = .idle
    var stage: Stage = .hidden
    /// Who draws the player. Video mode does, unless another screen borrowed it (an AI chat exercise, `ChatVideoPlayer`): the
    /// one picture view can have only one home at a time.
    enum Host: Equatable { case videoMode, borrowed }
    var host: Host = .videoMode
    /// Whether the person wants it playing; it may still be waiting for data.
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var ended = false
    /// The height of the picture being played.
    private(set) var height = 0
    private(set) var isPictureInPicture = false
    /// Where playback picked up from, for telling the person once.
    private(set) var resumedFrom: Double?
    /// Related videos fetched after the page's own.
    private(set) var moreRelated: [VideoItem] = []
    /// The videos played before this one in a row, for going back.
    private(set) var trail: [VideoItem] = []
    private(set) var peaks: [Double] = []
    /// Whether a picture can be shown for any moment of the video, for the seek bar and the moment tiles.
    private(set) var hasPreviews = false

    var rate: Float = 1 { didSet { if isPlaying { player.rate = rate } } }
    var isMuted = VideoPreferences.muted {
        didSet { player.isMuted = isMuted; VideoPreferences.muted = isMuted; configureAudio() }
    }
    var loops = false
    /// Fills the screen, cropping the picture's edges, instead of fitting all of it.
    var fills = false { didSet { surface.fills = fills } }
    /// While a finger moves the seek bar, the clock follows the finger, not the player.
    @ObservationIgnored var isScrubbing = false

    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var relatedTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var lastRecorded = Date.distantPast
    /// Playback time for the Usage page: the last tick while playing, and the seconds not yet handed over.
    @ObservationIgnored private var watchMark: Date?
    @ObservationIgnored private var watched: Double = 0
    @ObservationIgnored private var retried = false
    @ObservationIgnored private var pictureInPicture: AVPictureInPictureController?
    /// The picture is about to float, or floats: the audio session must not mix with other apps then, even without
    /// sound, because the system refuses Picture in Picture to a session that mixes.
    @ObservationIgnored private var floating = false
    @ObservationIgnored private var floatCheck: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    /// Draws stills out of the video's smallest plain file.
    @ObservationIgnored private var frames: AVAssetImageGenerator?
    @ObservationIgnored private var framesTask: Task<Void, Never>?
    @ObservationIgnored private let frameCache: NSCache<NSNumber, UIImage> = {
        let cache = NSCache<NSNumber, UIImage>()
        cache.countLimit = 240
        return cache
    }()
    /// One still stands for this many seconds.
    private static let frameStep = 4.0
    /// When playback stops by itself, if a sleep timer is set.
    private(set) var sleepsAt: Date?
    /// Censor is on: no frame of the video is drawn anywhere (the surface shows a strong blur of its picture instead),
    /// stills are blurred and the picture never floats; the sound, the controls and Up Next work as usual.
    private(set) var soundOnly = false
    @ObservationIgnored private var posterTask: Task<Void, Never>?

    override init() {
        super.init()
        player.isMuted = isMuted
        player.allowsExternalPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        observations = [
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                let status = player.timeControlStatus
                Task { @MainActor in self?.isBuffering = status == .waitingToPlayAtSpecifiedRate }
            }
        ]
        followCensor()
    }

    // MARK: Censor

    /// Applies Censor now and again whenever it is turned on or off.
    private func followCensor() {
        let on = withObservationTracking { CensorState.shared.settings.enabled } onChange: {
            Task { @MainActor [weak self] in self?.followCensor() }
        }
        guard on != soundOnly || surface.soundOnly != on else { return }
        soundOnly = on
        surface.soundOnly = on
        if on, pictureInPicture?.isPictureInPictureActive == true { pictureInPicture?.stopPictureInPicture() }
        updatePictureInPicture()
        updatePoster()
    }

    /// The strong blur the surface shows for the current video while Censor is on.
    private func updatePoster() {
        posterTask?.cancel()
        guard soundOnly, let item else { surface.poster = nil; return }
        if let cached = VideoThumbnailCache.shared.cached(item) { surface.poster = CensorVeil.shared.veilNow(cached); return }
        surface.poster = nil
        posterTask = Task { [weak self] in
            guard let image = await VideoThumbnailCache.shared.image(for: item), !Task.isCancelled else { return }
            let veiled = await CensorVeil.shared.veil(image)
            guard let self, !Task.isCancelled, self.soundOnly, self.item?.id == item.id else { return }
            self.surface.poster = veiled
        }
    }

    // MARK: What plays

    /// The videos waiting after this one: the person's own list first, then what the website relates to it.
    var related: [VideoItem] {
        var seen: Set<String> = item.map { [$0.id] } ?? []
        return ((detail?.related ?? []) + moreRelated).filter { seen.insert($0.id).inserted }
    }

    var upNext: VideoItem? {
        store.queue.first { $0.id != item?.id } ?? related.first { store.watch(for: $0)?.finished != true }
    }

    /// The pictures the current video can be played at, tallest first.
    var heights: [Int] {
        Array(Set((detail?.streams ?? []).filter { $0.kind == .hls }.map(\.height))).sorted(by: >)
    }

    /// Chooses what to play: the tallest picture that fits the person's limit, or the connection's when there is none.
    static func pick(_ streams: [VideoStream], limit: Int, expensive: Bool, constrained: Bool, lowPower: Bool) -> VideoStream? {
        let playable = streams.filter { $0.kind == .hls }.sorted { $0.height > $1.height }
        let candidates = playable.isEmpty ? streams.sorted { $0.height > $1.height } : playable
        let ceiling = limit > 0 ? limit : constrained ? 240 : expensive ? 480 : lowPower ? 720 : 1080
        return candidates.first { $0.height <= ceiling } ?? candidates.last
    }

    /// Plays a video in the full player. Opening the one already playing only brings the player back up.
    func open(_ item: VideoItem, keepsTrail: Bool = false) {
        if self.item?.id == item.id, phase != .idle {
            stage = .full
            if case .failed = phase { load(item, at: nil) }
            return
        }
        recordProgress(force: true)
        UsageRecorder.shared.add(.opened, .video)
        if !keepsTrail, let current = self.item {
            trail.append(current)
            if trail.count > 30 { trail.removeFirst() }
        }
        self.item = item
        detail = nil
        moreRelated = []
        peaks = []
        resetFrames()
        ended = false
        resumedFrom = nil
        retried = false
        clock.time = 0
        clock.duration = Double(item.duration)
        clock.buffered = 0
        rate = 1
        stage = .full
        store.dequeue(item)
        updatePoster()
        load(item, at: nil)
    }

    private func load(_ item: VideoItem, at position: Double?) {
        loading?.cancel()
        relatedTask?.cancel()
        phase = .loading
        isPlaying = true
        player.replaceCurrentItem(with: nil)
        let local = VideoDownloads.shared.localFile(for: item)
        if let local {
            // Kept on the device: it plays now, and what the page says about it arrives if there is a connection.
            let from = position ?? store.resumePosition(for: item)
            if position == nil, from > 0 { resumedFrom = from }
            play(VideoStream(kind: .mp4, height: VideoDownloads.shared.download(for: item)?.height ?? 0, width: 0, url: local), at: from)
        }
        loading = Task { [source] in
            do {
                var detail = try await source.detail(key: item.key)
                // The page's tags travel with the video, so saving it from here keeps them.
                detail.item.tags = detail.tags
                detail.item.categories = detail.categories.map(\.name)
                store.remember(detail)
                if local != nil {
                    guard !Task.isCancelled, self.item?.id == item.id else { return }
                    detail.item.thumbnailURL = item.thumbnailURL ?? detail.item.thumbnailURL
                    self.item = detail.item
                    self.detail = detail
                    peaks = VideoHeat.peaks(detail.heat, interval: detail.heatInterval)
                    loadMoreRelated(detail)
                    return
                }
                guard !Task.isCancelled, self.item?.id == item.id else { return }
                // The list's own picture stays: the page's one is another crop.
                detail.item.thumbnailURL = item.thumbnailURL ?? detail.item.thumbnailURL
                detail.item.previewURL = item.previewURL ?? detail.item.previewURL
                self.item = detail.item
                self.detail = detail
                peaks = VideoHeat.peaks(detail.heat, interval: detail.heatInterval)
                let from = position ?? store.resumePosition(for: detail.item)
                if position == nil, from > 0 { resumedFrom = from }
                try start(detail, at: from)
                loadMoreRelated(detail)
                prepareFrames(detail)
            } catch is CancellationError {
            } catch {
                guard self.item?.id == item.id, local == nil else { return }
                fail(error)
            }
        }
    }

    private func fail(_ error: Error) {
        isPlaying = false
        phase = .failed(error as? VideoError ?? ((error as? URLError) != nil ? .blocked : .unreadable))
    }

    private func start(_ detail: VideoDetail, at position: Double) throws {
        guard let stream = Self.pick(detail.streams, limit: VideoPreferences.quality, expensive: VideoNetwork.shared.isExpensive,
                                     constrained: VideoNetwork.shared.isConstrained, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled) else {
            throw VideoError.unreadable
        }
        play(stream, at: position)
    }

    private func play(_ stream: VideoStream, at position: Double) {
        height = stream.height
        // The media hosts answer only a player that says which website it plays for.
        let asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": source.playbackHeaders])
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = 12
        itemObservations = [
            playerItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
                let status = observed.status
                Task { @MainActor in self?.itemChanged(observed, status: status) }
            }
        ]
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        player.replaceCurrentItem(with: playerItem)
        if position > 1 {
            clock.time = position
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
        }
        configureAudio()
        if isPlaying { player.playImmediately(atRate: rate) }
        updatePictureInPicture()
    }

    private func itemChanged(_ playerItem: AVPlayerItem, status: AVPlayerItem.Status) {
        guard player.currentItem === playerItem else { return }
        switch status {
        case .readyToPlay:
            phase = .ready
            retried = false
            let duration = playerItem.duration.seconds
            if duration.isFinite, duration > 0 { clock.duration = duration }
        case .failed:
            // A stream address lasts an hour or two. A page read again gives a new one, once.
            guard !retried, let item else { fail(VideoError.blocked); return }
            retried = true
            let position = clock.time
            Task {
                await source.forget(key: item.key)
                guard self.item?.id == item.id else { return }
                load(item, at: position)
            }
        default: break
        }
    }

    private func loadMoreRelated(_ detail: VideoDetail) {
        relatedTask = Task { [source] in
            guard let more = try? await source.related(detail), !Task.isCancelled, self.item?.id == detail.item.id else { return }
            moreRelated = more
        }
    }

    // MARK: Controls

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard item != nil else { return }
        if ended { ended = false; seek(to: 0) }
        isPlaying = true
        configureAudio()
        updatePictureInPicture()
        if phase == .ready { player.playImmediately(atRate: rate) }
        updateIdleTimer()
    }

    func pause() {
        isPlaying = false
        player.pause()
        recordProgress(force: true)
        updateIdleTimer()
    }

    func seek(to seconds: Double, precise: Bool = true) {
        let target = min(max(0, seconds), max(0, clock.duration - 0.5))
        clock.time = target
        if ended, target < clock.duration - 1 { ended = false }
        let tolerance = precise ? CMTime.zero : CMTime(seconds: 2, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    func skip(by seconds: Double) { seek(to: clock.time + seconds) }

    /// The next most-watched moment after where the video is, or the first again after the last.
    var nextPeak: Double? { peaks.first { $0 > clock.time + 4 } ?? peaks.first }

    func jumpToNextPeak() {
        guard let peak = nextPeak else { return }
        // A few seconds early, so the moment is seen coming.
        seek(to: max(0, peak - 3))
        if !isPlaying { play() }
    }

    /// Plays the current video at another picture size, from the same moment. 0 chooses by the connection.
    func setQuality(_ limit: Int) {
        VideoPreferences.quality = limit
        guard let detail, let stream = Self.pick(detail.streams, limit: limit, expensive: VideoNetwork.shared.isExpensive,
                                                constrained: VideoNetwork.shared.isConstrained,
                                                lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled), stream.height != height else { return }
        phase = .loading
        play(stream, at: clock.time)
    }

    func playNext() {
        guard let next = upNext else { return }
        open(next)
    }

    func playPrevious() {
        guard let previous = trail.popLast() else { seek(to: 0); return }
        open(previous, keepsTrail: true)
    }

    func retry() {
        guard let item else { return }
        retried = false
        Task {
            await source.forget(key: item.key)
            load(item, at: clock.time > 1 ? clock.time : nil)
        }
    }

    @ObservationIgnored private var learned: String?
    func minimize() { if item != nil { stage = .mini } }

    /// Stops the video and puts the player away.
    func close() {
        recordProgress(force: true)
        loading?.cancel()
        relatedTask?.cancel()
        sleepTask?.cancel()
        sleepsAt = nil
        player.replaceCurrentItem(with: nil)
        if pictureInPicture?.isPictureInPictureActive == true { pictureInPicture?.stopPictureInPicture() }
        item = nil
        detail = nil
        resetFrames()
        moreRelated = []
        trail = []
        peaks = []
        phase = .idle
        stage = .hidden
        isPlaying = false
        ended = false
        updateIdleTimer()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Pauses after a while, for watching in bed. Nil turns the timer off.
    func sleep(after minutes: Int?) {
        sleepTask?.cancel()
        guard let minutes else { sleepsAt = nil; return }
        let fire = Date().addingTimeInterval(Double(minutes) * 60)
        sleepsAt = fire
        sleepTask = Task {
            try? await Task.sleep(for: .seconds(Double(minutes) * 60))
            guard !Task.isCancelled else { return }
            sleepsAt = nil
            pause()
        }
    }

    // MARK: Following the player

    private func tick(_ seconds: Double) {
        guard seconds.isFinite, phase == .ready else { return }
        if !isScrubbing { clock.time = seconds }
        // Ticks come four times a second while playing; a gap (a stall, the app asleep) counts as one second at most.
        let moment = Date()
        if isPlaying, !isScrubbing, let mark = watchMark { watched += min(1, max(0, moment.timeIntervalSince(mark))) }
        watchMark = isPlaying && !isScrubbing ? moment : nil
        if let range = player.currentItem?.loadedTimeRanges.first?.timeRangeValue {
            let end = (range.start + range.duration).seconds
            if end.isFinite { clock.buffered = end }
        }
        recordProgress(force: false)
    }

    private func reachedEnd() {
        if loops {
            player.seek(to: .zero)
            player.playImmediately(atRate: rate)
            return
        }
        ended = true
        isPlaying = false
        clock.time = clock.duration
        recordProgress(force: true)
        updateIdleTimer()
    }

    /// Notes where the video is, every few seconds and whenever it stops.
    private func recordProgress(force: Bool) {
        guard let item, phase == .ready, clock.duration > 0 else { return }
        guard force || Date().timeIntervalSince(lastRecorded) >= 5 else { return }
        lastRecorded = Date()
        if watched > 0 { UsageRecorder.shared.add(.viewing, .video, watched); watched = 0 }
        store.record(item, position: clock.time, duration: clock.duration)
        // A video watched for a while, not one glanced at, tells Smart what the person likes.
        if learned != item.id, let detail, detail.item.id == item.id, clock.time >= min(45, clock.duration * 0.25) {
            learned = item.id
            store.learn(from: detail)
        }
    }

    private func configureAudio() {
        guard item != nil else { return }
        let session = AVAudioSession.sharedInstance()
        // Without sound, whatever the person is listening to keeps playing.
        try? session.setCategory(.playback, mode: .moviePlayback, options: isMuted && !floating ? [.mixWithOthers] : [])
        try? session.setActive(true)
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isPlaying && stage != .hidden
    }

    /// The app left the front, or video mode was left for another mode.
    /// `background`: the app itself went to the background, where a playing video may float instead of stopping.
    func leftScreen(background: Bool = false) {
        guard !isPictureInPicture else { return }
        if background, floating, isPlaying {
            // The system starts Picture in Picture a moment after the app leaves; pausing now would cancel it. If it has
            // not started shortly after, the video stops as it does with the setting off.
            floatCheck?.cancel()
            floatCheck = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, !Task.isCancelled, !self.isPictureInPicture, UIApplication.shared.applicationState == .background else { return }
                self.settleAudio()
                if self.isPlaying { self.pause() }
            }
            return
        }
        if isPlaying { pause() }
    }

    /// The app is about to leave the front (app switcher, Home, a banner): a playing video gets ready to float.
    func willLeaveFront() {
        updatePictureInPicture()
        guard canPictureInPicture, pictureInPicture != nil, isPlaying, stage != .hidden, !isPictureInPicture, !floating else { return }
        floating = true
        configureAudio()
    }

    /// The app is in front again without a floating picture: a silent video goes back to mixing with other apps.
    func cameToFront() {
        floatCheck?.cancel()
        if !isPictureInPicture { settleAudio() }
    }

    private func settleAudio() {
        guard floating else { return }
        floating = false
        configureAudio()
    }

    // MARK: Picture in Picture

    /// Off unless turned on in Settings: the menu item and leaving the app both follow the switch.
    /// With Censor on it never floats: the floating window would show the frames the player hides.
    var canPictureInPicture: Bool { VideoPreferences.pictureInPicture && !soundOnly && AVPictureInPictureController.isPictureInPictureSupported() }

    private func updatePictureInPicture() {
        pictureInPicture?.canStartPictureInPictureAutomaticallyFromInline = VideoPreferences.pictureInPicture && !soundOnly
        guard canPictureInPicture else { return }
        if pictureInPicture == nil {
            pictureInPicture = AVPictureInPictureController(playerLayer: surface.playerLayer)
            pictureInPicture?.delegate = self
        }
        pictureInPicture?.canStartPictureInPictureAutomaticallyFromInline = VideoPreferences.pictureInPicture && !soundOnly
    }

    func togglePictureInPicture() {
        updatePictureInPicture()
        guard let pictureInPicture, canPictureInPicture || pictureInPicture.isPictureInPictureActive else { return }
        if pictureInPicture.isPictureInPictureActive { pictureInPicture.stopPictureInPicture(); return }
        floating = true
        configureAudio()
        // A controller made a moment ago, or a session changed a moment ago, is not ready at once: wait briefly for it.
        Task { @MainActor [weak self] in
            for _ in 0..<20 where !pictureInPicture.isPictureInPicturePossible { try? await Task.sleep(for: .milliseconds(50)) }
            guard let self, self.item != nil else { return }
            if pictureInPicture.isPictureInPicturePossible { pictureInPicture.startPictureInPicture() } else { self.settleAudio() }
        }
    }

    // MARK: Stills

    private func resetFrames() {
        framesTask?.cancel()
        frames?.cancelAllCGImageGeneration()
        frames = nil
        frameCache.removeAllObjects()
        hasPreviews = false
    }

    /// Finds where stills of this video can come from. The website's own sheets of small pictures exist for
    /// older videos only, so stills are drawn from the video's smallest plain file, which every video has;
    /// the sheets are the fallback.
    private func prepareFrames(_ detail: VideoDetail) {
        framesTask = Task { [source] in
            let files = (try? await source.files(detail)) ?? []
            guard !Task.isCancelled, self.item?.id == detail.item.id else { return }
            if let smallest = files.min(by: { $0.height < $1.height }) {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: smallest.url, options: ["AVURLAssetHTTPHeaderFieldsKey": source.playbackHeaders]))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 384, height: 384)
                // Any frame near the moment will do, which lets it take the nearest one it can decode at once.
                generator.requestedTimeToleranceBefore = CMTime(seconds: Self.frameStep, preferredTimescale: 600)
                generator.requestedTimeToleranceAfter = CMTime(seconds: Self.frameStep, preferredTimescale: 600)
                frames = generator
            }
            let works = await previewTile(at: min(30, clock.duration / 2)) != nil
            guard !Task.isCancelled, self.item?.id == detail.item.id else { return }
            if works { hasPreviews = true; return }
            frames = nil
            let sheet = await previewTile(at: 0)
            guard !Task.isCancelled, self.item?.id == detail.item.id else { return }
            hasPreviews = sheet != nil
        }
    }

    /// A still of the video at a moment, for the seek bar and the moment tiles; with Censor on, only a strong blur of it.
    func previewTile(at seconds: Double) async -> UIImage? {
        guard let still = await rawPreviewTile(at: seconds) else { return nil }
        return soundOnly ? await CensorVeil.shared.veil(still) : still
    }

    private func rawPreviewTile(at seconds: Double) async -> UIImage? {
        guard seconds.isFinite else { return nil }
        if let frames {
            let slot = (max(0, seconds) / Self.frameStep).rounded(.down)
            if let cached = frameCache.object(forKey: NSNumber(value: slot)) { return cached }
            guard let made = try? await frames.image(at: CMTime(seconds: slot * Self.frameStep, preferredTimescale: 600)) else { return nil }
            let image = UIImage(cgImage: made.image)
            frameCache.setObject(image, forKey: NSNumber(value: slot))
            return image
        }
        guard let (sheet, rect) = detail?.storyboard?.tile(at: seconds),
              let image = await VideoThumbnailCache.shared.image(url: sheet), let source = image.cgImage,
              let tile = source.cropping(to: rect.applying(CGAffineTransform(scaleX: image.scale, y: image.scale))) else { return nil }
        return UIImage(cgImage: tile)
    }
}

extension VideoPlayback: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        // At once, not a hop later: the app going to the background asks right after this whether the picture floats.
        if Thread.isMainThread { MainActor.assumeIsolated { self.isPictureInPicture = true; self.floating = true } }
        else { Task { @MainActor in self.isPictureInPicture = true; self.floating = true } }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.isPictureInPicture = false
            if UIApplication.shared.applicationState == .active { self.settleAudio() } else if self.isPlaying { self.pause(); self.settleAudio() }
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in
            self.isPictureInPicture = false
            if UIApplication.shared.applicationState == .active { self.settleAudio() }
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            if self.item != nil { self.stage = .full }
            completionHandler(true)
        }
    }
}

/// The view the video is drawn in. One view for the whole app: the full player and the small one
/// show the same view, so the picture never restarts when the player changes size.
final class VideoSurfaceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var fills = false { didSet { playerLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect } }
    private let player: AVPlayer
    private let cover = VideoSoundOnlyCover()

    /// With Censor on the layer lets go of the player, so no frame is ever drawn while its sound plays on,
    /// and a strong blur of the video's picture covers the surface with a small notice.
    var soundOnly = false {
        didSet {
            guard soundOnly != oldValue else { return }
            playerLayer.player = soundOnly ? nil : player
            cover.isHidden = !soundOnly
        }
    }
    var poster: UIImage? {
        get { cover.poster.image }
        set { cover.poster.image = newValue }
    }

    init(player: AVPlayer) {
        self.player = player
        super.init(frame: .zero)
        backgroundColor = .black
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        isUserInteractionEnabled = false
        cover.frame = bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.isHidden = true
        addSubview(cover)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// What the video surface shows with Censor on: the strongly blurred picture and "Sound only".
private final class VideoSoundOnlyCover: UIView {
    let poster = UIImageView()
    private let notice = UILabel()
    private let badge = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        poster.contentMode = .scaleAspectFill
        poster.clipsToBounds = true
        addSubview(poster)
        let text = NSMutableAttributedString(attachment: NSTextAttachment(image: UIImage(systemName: "speaker.wave.2.fill") ?? UIImage()))
        text.append(NSAttributedString(string: " " + L10n.text("censor.video.soundOnly")))
        notice.attributedText = text
        notice.font = .preferredFont(forTextStyle: .footnote)
        notice.adjustsFontForContentSizeCategory = true
        notice.textColor = .white
        notice.textAlignment = .center
        badge.layer.cornerRadius = 14
        badge.clipsToBounds = true
        badge.contentView.addSubview(notice)
        addSubview(badge)
        isAccessibilityElement = true
        accessibilityLabel = L10n.text("censor.video.soundOnly")
        accessibilityIdentifier = "video.censor.soundOnly"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        poster.frame = bounds
        let size = notice.sizeThatFits(CGSize(width: bounds.width - 48, height: 60))
        let badgeSize = CGSize(width: min(bounds.width - 24, size.width + 24), height: size.height + 12)
        badge.frame = CGRect(x: (bounds.width - badgeSize.width) / 2, y: bounds.midY + 44, width: badgeSize.width, height: badgeSize.height)
        notice.frame = badge.bounds
        // The small player is too short for words; its blur says enough.
        badge.isHidden = bounds.height < 160
    }
}
