import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart' as vp;

import '../censor/censor_settings.dart';
import '../content/manga_urls.dart' show ContentPreferences;
import '../support/privacy_settings.dart';
import 'video_sources.dart';
import 'video_downloads.dart';
import 'video_models.dart';
import 'video_store.dart';
import 'video_thumbnail_cache.dart';
import '../usage/usage_ledger.dart';
import '../usage/usage_recorder.dart';

/// Video mode's own choices, kept on this device under the keys the iOS app uses.
enum VideoPreviews { always, wifi, never }

abstract final class VideoPreferences {
  /// Videos start without sound until the person turns it on; the choice is then remembered.
  static bool get muted => ContentPreferences.defaults.boolean('video.muted') ?? true;
  static set muted(bool value) => ContentPreferences.defaults.set('video.muted', value);

  static VideoPreviews get previews =>
      VideoPreviews.values.where((value) => value.name == ContentPreferences.defaults.string('video.previews')).firstOrNull ?? VideoPreviews.always;
  static set previews(VideoPreviews value) => ContentPreferences.defaults.set('video.previews', value.name);

  /// The tallest picture to play, or 0 to choose by the connection.
  static int get quality => ContentPreferences.defaults.integer('video.quality');
  static set quality(int value) => ContentPreferences.defaults.set('video.quality', value);

  static bool get autoplaysNext => ContentPreferences.defaults.boolean('video.autoplayNext') ?? true;
  static set autoplaysNext(bool value) => ContentPreferences.defaults.set('video.autoplayNext', value);

  static int get skipSeconds {
    final value = ContentPreferences.defaults.integer('video.skip');
    return value > 0 ? value : 10;
  }

  static set skipSeconds(int value) => ContentPreferences.defaults.set('video.skip', value);

  /// Keeps playing in a small window when the app is left. Off unless turned on in Video Playback.
  static bool get pictureInPicture => ContentPreferences.defaults.boolean('video.pip') ?? false;
  static set pictureInPicture(bool value) => ContentPreferences.defaults.set('video.pip', value);

  /// Saved shows the videos watched lately as a folder.
  static bool get showsRecentInSaved => ContentPreferences.defaults.boolean('video.showsRecentInSaved') ?? true;
  static set showsRecentInSaved(bool value) => ContentPreferences.defaults.set('video.showsRecentInSaved', value);
}

/// The connection's kind and the battery saver, for choosing a picture size and whether previews play.
/// Android tells them through the app's screen channel; until it has, nothing is assumed.
abstract final class VideoNetwork {
  static const _channel = MethodChannel('work.nextline.tegnal/screen');

  /// Mobile data or a hotspot.
  static bool isExpensive = false;

  /// Data Saver.
  static bool isConstrained = false;

  /// Battery Saver.
  static bool lowPower = false;

  static Future<void> refresh() async {
    try {
      final value = await _channel.invokeMapMethod<String, Object?>('network');
      isExpensive = value?['metered'] == true;
      isConstrained = value?['constrained'] == true;
      lowPower = value?['lowPower'] == true;
    } on Object {
      // Desktop builds and tests have no such channel.
    }
  }
}

/// The moments of a video that are watched again the most, from the website's own counts.
abstract final class VideoHeat {
  /// Where the peaks start, in seconds: the tops that stand clear of the video's usual level, at least [spacing] apart.
  static List<double> peaks(List<double> heat, int interval, {int spacing = 30, int limit = 8}) {
    if (heat.length < 6 || interval <= 0) return [];
    // A little smoothing, so one noisy stretch is not a peak.
    final smooth = [
      for (var index = 0; index < heat.length; index++)
        () {
          final window = heat.sublist(math.max(0, index - 1), math.min(heat.length - 1, index + 1) + 1);
          return window.reduce((a, b) => a + b) / window.length;
        }(),
    ];
    final mean = smooth.reduce((a, b) => a + b) / smooth.length;
    final deviation = math.sqrt(smooth.map((value) => (value - mean) * (value - mean)).reduce((a, b) => a + b) / smooth.length);
    final floor = mean + deviation * 0.5;
    final tops = <(int, double)>[];
    for (var index = 2; index < smooth.length - 1; index++) {
      if (smooth[index] >= floor && smooth[index] >= smooth[index - 1] && smooth[index] > smooth[index + 1]) tops.add((index, smooth[index]));
    }
    // Swift's sort is not stable either way, but the tallest come first; equal heights keep their order.
    final ordered = [...tops.indexed]..sort((a, b) => b.$2.$2 != a.$2.$2 ? b.$2.$2.compareTo(a.$2.$2) : a.$1.compareTo(b.$1));
    final chosen = <int>[];
    for (final (_, top) in ordered) {
      if (chosen.length >= limit) break;
      if (chosen.every((index) => (index - top.$1).abs() * interval >= spacing)) chosen.add(top.$1);
    }
    chosen.sort();
    return [for (final index in chosen) (index * interval).toDouble()];
  }
}

/// Where the playing video is. Kept apart from [VideoPlayback] so only the seek bar redraws four times a second.
class VideoClock extends ChangeNotifier {
  double _time = 0, _duration = 0, _buffered = 0;
  double get time => _time;
  double get duration => _duration;
  double get buffered => _buffered;
  double get fraction => _duration > 0 ? (_time / _duration).clamp(0.0, 1.0) : 0;

  void set({double? time, double? duration, double? buffered}) {
    var changed = false;
    if (time != null && time != _time) {
      _time = time;
      changed = true;
    }
    if (duration != null && duration != _duration) {
      _duration = duration;
      changed = true;
    }
    if (buffered != null && buffered != _buffered) {
      _buffered = buffered;
      changed = true;
    }
    if (changed) notifyListeners();
  }
}

enum VideoPhaseKind { idle, loading, ready, failed }

/// `full` covers the screen, `mini` is the bar above the tabs.
enum VideoStage { hidden, full, mini }

/// Who draws the player: video mode, unless another screen borrowed it (an AI chat exercise, `ChatVideoPlayer`).
enum VideoHost { videoMode, borrowed }

/// A still of the video at a moment: a tile of one of the website's picture sheets.
class VideoStill {
  const VideoStill(this.image, this.rect);
  final ui.Image image;
  final ui.Rect rect;
}

/// The one video playing in video mode, ported from `VideoPlayback.swift`: what it is, how far along, and
/// where on screen it is shown. It outlives the screens that show it, so a video carries on from the full
/// player to the small one.
class VideoPlayback extends ChangeNotifier {
  VideoPlayback({VideoProviding? source, VideoStore? store}) : source = source ?? VideoSources.current, store = store ?? VideoStore.shared {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'pictureInPictureChanged') {
        isPictureInPicture = call.arguments == true;
        notifyListeners();
      }
      return null;
    });
    CensorState.shared?.addListener(_censorChanged);
  }

  // MARK: Censor

  /// Censor is on: no frame of the video is drawn anywhere (the surface shows a strong blur of its picture instead),
  /// stills are blurred and the picture never floats; the sound, the controls and Up Next work as usual.
  bool get soundOnly => CensorState.shared?.enabled ?? false;
  bool _wasSoundOnly = CensorState.shared?.enabled ?? false;

  /// Applies Censor whenever it is turned on or off.
  void _censorChanged() {
    if (soundOnly == _wasSoundOnly) return;
    _wasSoundOnly = soundOnly;
    _armPictureInPicture();
    notifyListeners();
  }

  static VideoPlayback? _shared;
  static VideoPlayback get shared => _shared ??= VideoPlayback();
  static set shared(VideoPlayback value) => _shared = value;

  static const _channel = MethodChannel('work.nextline.tegnal/screen');

  VideoProviding source;
  VideoStore store;
  final clock = VideoClock();

  /// The player of the current stream; replaced when another stream plays.
  vp.VideoPlayerController? controller;

  VideoItem? item;
  VideoDetail? detail;
  VideoPhaseKind phase = VideoPhaseKind.idle;
  VideoError? failure;
  VideoStage _stage = VideoStage.hidden;

  /// Who draws the player ([VideoHost]); only that one does, as on iOS.
  VideoHost host = VideoHost.videoMode;

  /// Whether the person wants it playing; it may still be waiting for data.
  bool isPlaying = false;
  bool isBuffering = false;
  bool ended = false;

  /// The height of the picture being played.
  int height = 0;
  bool isPictureInPicture = false;

  /// Where playback picked up from, for telling the person once.
  double? resumedFrom;

  /// Related videos fetched after the page's own.
  List<VideoItem> moreRelated = [];

  /// The videos played before this one in a row, for going back.
  List<VideoItem> trail = [];
  List<double> peaks = [];

  /// Whether a picture can be shown for any moment of the video, for the seek bar and the moment tiles.
  bool hasPreviews = false;

  double _rate = 1;
  bool _muted = VideoPreferences.muted;
  bool _loops = false;
  bool _fills = false;

  /// While a finger moves the seek bar, the clock follows the finger, not the player.
  bool isScrubbing = false;

  int _generation = 0;
  Timer? _ticker;
  Timer? _sleepTimer;
  DateTime _lastRecorded = DateTime.fromMillisecondsSinceEpoch(0);
  /// Playback time for the Usage page: the last tick while playing, and the seconds not yet handed over.
  DateTime? _watchMark;
  double _watched = 0;
  bool _retried = false;
  String? _learned;

  /// When playback stops by itself, if a sleep timer is set.
  DateTime? sleepsAt;
  final _sheets = <String, ui.Image>{};

  VideoStage get stage => _stage;
  set stage(VideoStage value) {
    if (value == _stage) return;
    _stage = value;
    _keepAwake();
    _armPictureInPicture();
    notifyListeners();
  }

  double get rate => _rate;
  set rate(double value) {
    _rate = value;
    if (isPlaying) controller?.setPlaybackSpeed(value);
    notifyListeners();
  }

  bool get isMuted => _muted;
  set isMuted(bool value) {
    _muted = value;
    VideoPreferences.muted = value;
    controller?.setVolume(value ? 0 : 1);
    notifyListeners();
  }

  bool get loops => _loops;
  set loops(bool value) {
    _loops = value;
    notifyListeners();
  }

  /// Fills the screen, cropping the picture's edges, instead of fitting all of it.
  bool get fills => _fills;
  set fills(bool value) {
    _fills = value;
    notifyListeners();
  }

  // MARK: What plays

  /// The videos waiting after this one: what the website relates to it.
  List<VideoItem> get related {
    final seen = <String>{?item?.id};
    return [...?detail?.related, ...moreRelated].where((other) => seen.add(other.id)).toList();
  }

  VideoItem? get upNext =>
      store.queue.where((other) => other.id != item?.id).firstOrNull ?? related.where((other) => store.watch(other)?.finished != true).firstOrNull;

  /// The pictures the current video can be played at, tallest first.
  List<int> get heights {
    final values = {
      for (final stream in detail?.streams ?? const <VideoStream>[])
        if (stream.kind == VideoStreamKind.hls) stream.height,
    }.toList();
    return values..sort((a, b) => b.compareTo(a));
  }

  /// Chooses what to play: the tallest picture that fits the person's limit, or the connection's when there is none.
  static VideoStream? pick(List<VideoStream> streams, {required int limit, required bool expensive, required bool constrained, required bool lowPower}) {
    final playable = streams.where((stream) => stream.kind == VideoStreamKind.hls).toList()..sort((a, b) => b.height.compareTo(a.height));
    final candidates = playable.isEmpty ? ([...streams]..sort((a, b) => b.height.compareTo(a.height))) : playable;
    final ceiling = limit > 0
        ? limit
        : constrained
        ? 240
        : expensive
        ? 480
        : lowPower
        ? 720
        : 1080;
    return candidates.where((stream) => stream.height <= ceiling).firstOrNull ?? candidates.lastOrNull;
  }

  /// Plays a video in the full player. Opening the one already playing only brings the player back up.
  void open(VideoItem next, {bool keepsTrail = false}) {
    if (item?.id == next.id && phase != VideoPhaseKind.idle) {
      stage = VideoStage.full;
      if (phase == VideoPhaseKind.failed) _load(next, null);
      return;
    }
    _recordProgress(force: true);
    UsageRecorder.shared.add(UsageKind.opened, UsageArea.video);
    final current = item;
    if (!keepsTrail && current != null) {
      trail.add(current);
      if (trail.length > 30) trail.removeAt(0);
    }
    item = next;
    detail = null;
    moreRelated = [];
    peaks = [];
    hasPreviews = false;
    _sheets.clear();
    ended = false;
    resumedFrom = null;
    _retried = false;
    clock.set(time: 0, duration: next.duration.toDouble(), buffered: 0);
    _rate = 1;
    _stage = VideoStage.full;
    store.dequeue(next);
    _load(next, null);
  }

  void _load(VideoItem listed, double? position) {
    final generation = ++_generation;
    phase = VideoPhaseKind.loading;
    failure = null;
    isPlaying = true;
    _disposeController();
    notifyListeners();
    unawaited(VideoNetwork.refresh());
    final local = VideoDownloads.shared.localFile(listed);
    if (local != null) {
      // Kept on the device: it plays now, and what the page says about it arrives if there is a connection.
      final from = position ?? store.resumePosition(listed);
      if (position == null && from > 0) resumedFrom = from;
      unawaited(
        _play(
          VideoStream(kind: VideoStreamKind.mp4, height: VideoDownloads.shared.download(listed)?.height ?? 0, width: 0, url: local.uri.toString()),
          from,
          generation,
          file: local,
        ),
      );
    }
    () async {
      try {
        final found = await source.detail(listed.key);
        if (generation != _generation || item?.id != listed.id) return;
        // The page's tags travel with the video, so saving it from here keeps them.
        found.item
          ..tags = [...found.tags]
          ..categories = [for (final category in found.categories) category.name];
        store.remember(found);
        if (local != null) {
          found.item.thumbnailURL = listed.thumbnailURL ?? found.item.thumbnailURL;
          item = found.item;
          detail = found;
          peaks = VideoHeat.peaks(found.heat, found.heatInterval);
          _loadMoreRelated(found, generation);
          _prepareStills(found, generation);
          notifyListeners();
          return;
        }
        // The list's own picture stays: the page's one is another crop.
        found.item.thumbnailURL = listed.thumbnailURL ?? found.item.thumbnailURL;
        found.item.previewURL = listed.previewURL ?? found.item.previewURL;
        item = found.item;
        detail = found;
        peaks = VideoHeat.peaks(found.heat, found.heatInterval);
        final from = position ?? store.resumePosition(found.item);
        if (position == null && from > 0) resumedFrom = from;
        await _start(found, from, generation);
        _loadMoreRelated(found, generation);
        _prepareStills(found, generation);
      } on Object catch (error) {
        if (generation != _generation || item?.id != listed.id || local != null) return;
        _fail(error);
      }
    }();
  }

  void _fail(Object error) {
    isPlaying = false;
    phase = VideoPhaseKind.failed;
    failure = error is VideoError ? error : VideoError.blocked;
    _keepAwake();
    notifyListeners();
  }

  Future<void> _start(VideoDetail found, double position, int generation) async {
    final stream = pick(
      found.streams,
      limit: VideoPreferences.quality,
      expensive: VideoNetwork.isExpensive,
      constrained: VideoNetwork.isConstrained,
      lowPower: VideoNetwork.lowPower,
    );
    if (stream == null) throw VideoError.unreadable;
    await _play(stream, position, generation);
  }

  Future<void> _play(VideoStream stream, double position, int generation, {File? file}) async {
    height = stream.height;
    _disposeController();
    // The media hosts answer only a player that says which website it plays for.
    final next = file != null
        ? vp.VideoPlayerController.file(file, videoPlayerOptions: vp.VideoPlayerOptions(mixWithOthers: _muted))
        : vp.VideoPlayerController.networkUrl(
            Uri.parse(stream.url),
            formatHint: stream.kind == VideoStreamKind.hls ? vp.VideoFormat.hls : null,
            httpHeaders: source.playbackHeaders,
            // Without sound, whatever the person is listening to keeps playing.
            videoPlayerOptions: vp.VideoPlayerOptions(mixWithOthers: _muted),
          );
    controller = next;
    next.addListener(_changed);
    notifyListeners();
    try {
      await next.initialize();
    } on Object {
      if (generation != _generation || controller != next) return;
      if (file != null) return _fail(VideoError.unreadable);
      return _streamFailed();
    }
    if (generation != _generation || controller != next) return;
    await next.setVolume(_muted ? 0 : 1);
    if (position > 1) {
      clock.set(time: position);
      await next.seekTo(Duration(milliseconds: (position * 1000).round()));
    }
    phase = VideoPhaseKind.ready;
    _retried = false;
    final duration = next.value.duration.inMilliseconds / 1000;
    if (duration > 0) clock.set(duration: duration);
    if (isPlaying) {
      await next.play();
      if (_rate != 1) await next.setPlaybackSpeed(_rate);
    }
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) => _tick());
    _keepAwake();
    _armPictureInPicture();
    notifyListeners();
  }

  /// A stream address lasts an hour or two. A page read again gives a new one, once.
  Future<void> _streamFailed() async {
    final current = item;
    if (_retried || current == null) return _fail(VideoError.blocked);
    _retried = true;
    final position = clock.time;
    await source.forget(current.key);
    if (item?.id != current.id) return;
    _load(current, position);
  }

  void _changed() {
    final value = controller?.value;
    if (value == null || !value.isInitialized) return;
    if (value.hasError && phase != VideoPhaseKind.failed) {
      unawaited(_streamFailed());
      return;
    }
    final buffering = value.isBuffering;
    if (buffering != isBuffering) {
      isBuffering = buffering;
      notifyListeners();
    }
    final duration = value.duration.inMilliseconds / 1000;
    if (!_loops && !ended && duration > 0 && value.position.inMilliseconds / 1000 >= duration - 0.3 && !value.isPlaying && isPlaying) _reachedEnd();
  }

  void _loadMoreRelated(VideoDetail found, int generation) {
    () async {
      try {
        final more = await source.related(found);
        if (generation != _generation || item?.id != found.item.id) return;
        moreRelated = more;
        notifyListeners();
      } on Object {
        // The page's own related videos are enough.
      }
    }();
  }

  // MARK: Controls

  void togglePlay() => isPlaying ? pause() : play();

  void play() {
    if (item == null) return;
    if (ended) {
      ended = false;
      seek(0);
    }
    isPlaying = true;
    if (phase == VideoPhaseKind.ready) {
      controller?.play();
      if (_rate != 1) controller?.setPlaybackSpeed(_rate);
    }
    _keepAwake();
    notifyListeners();
  }

  void pause() {
    isPlaying = false;
    controller?.pause();
    _recordProgress(force: true);
    _keepAwake();
    notifyListeners();
  }

  void seek(double seconds, {bool precise = true}) {
    final target = seconds.clamp(0.0, math.max(0.0, clock.duration - 0.5)).toDouble();
    clock.set(time: target);
    if (ended && target < clock.duration - 1) {
      ended = false;
      notifyListeners();
    }
    controller?.seekTo(Duration(milliseconds: (target * 1000).round()));
  }

  void skip(double seconds) => seek(clock.time + seconds);

  /// The next most-watched moment after where the video is, or the first again after the last.
  double? get nextPeak => peaks.where((peak) => peak > clock.time + 4).firstOrNull ?? peaks.firstOrNull;

  void jumpToNextPeak() {
    final peak = nextPeak;
    if (peak == null) return;
    // A few seconds early, so the moment is seen coming.
    seek(math.max(0, peak - 3));
    if (!isPlaying) play();
  }

  /// Plays the current video at another picture size, from the same moment. 0 chooses by the connection.
  void setQuality(int limit) {
    VideoPreferences.quality = limit;
    final found = detail;
    if (found == null) return;
    final stream = pick(
      found.streams,
      limit: limit,
      expensive: VideoNetwork.isExpensive,
      constrained: VideoNetwork.isConstrained,
      lowPower: VideoNetwork.lowPower,
    );
    if (stream == null || stream.height == height) return notifyListeners();
    phase = VideoPhaseKind.loading;
    notifyListeners();
    unawaited(_play(stream, clock.time, _generation));
  }

  void playNext() {
    final next = upNext;
    if (next != null) open(next);
  }

  void playPrevious() {
    if (trail.isEmpty) return seek(0);
    open(trail.removeLast(), keepsTrail: true);
  }

  void retry() {
    final current = item;
    if (current == null) return;
    _retried = false;
    () async {
      await source.forget(current.key);
      _load(current, clock.time > 1 ? clock.time : null);
    }();
  }

  void minimize() {
    if (item != null) stage = VideoStage.mini;
  }

  /// Stops the video and puts the player away.
  void close() {
    _recordProgress(force: true);
    _generation++;
    _sleepTimer?.cancel();
    sleepsAt = null;
    _disposeController();
    item = null;
    detail = null;
    _sheets.clear();
    hasPreviews = false;
    moreRelated = [];
    trail = [];
    peaks = [];
    phase = VideoPhaseKind.idle;
    _stage = VideoStage.hidden;
    isPlaying = false;
    ended = false;
    _keepAwake();
    _armPictureInPicture();
    notifyListeners();
  }

  /// Pauses after a while, for watching in bed. Null turns the timer off.
  void sleep(int? minutes) {
    _sleepTimer?.cancel();
    if (minutes == null) {
      sleepsAt = null;
      return notifyListeners();
    }
    sleepsAt = DateTime.now().add(Duration(minutes: minutes));
    _sleepTimer = Timer(Duration(minutes: minutes), () {
      sleepsAt = null;
      pause();
    });
    notifyListeners();
  }

  void _disposeController() {
    _ticker?.cancel();
    _ticker = null;
    final old = controller;
    controller = null;
    if (old != null) {
      old.removeListener(_changed);
      unawaited(old.dispose());
    }
  }

  // MARK: Following the player

  void _tick() {
    final value = controller?.value;
    if (value == null || !value.isInitialized || phase != VideoPhaseKind.ready) return;
    final seconds = value.position.inMilliseconds / 1000;
    final buffered = value.buffered.isEmpty ? null : value.buffered.map((range) => range.end.inMilliseconds / 1000).reduce((a, b) => math.max(a, b));
    clock.set(time: isScrubbing ? null : seconds, buffered: buffered);
    // Ticks come four times a second while playing; a gap (a stall, the app asleep) counts as one second at most.
    final moment = DateTime.now(), mark = _watchMark;
    final playing = isPlaying && value.isPlaying && !isScrubbing;
    if (playing && mark != null) _watched += math.min(1.0, math.max(0.0, moment.difference(mark).inMilliseconds / 1000));
    _watchMark = playing ? moment : null;
    if (_loops && value.duration > Duration.zero && value.position >= value.duration - const Duration(milliseconds: 300)) {
      controller?.seekTo(Duration.zero);
      controller?.play();
    }
    _recordProgress(force: false);
  }

  void _reachedEnd() {
    ended = true;
    isPlaying = false;
    clock.set(time: clock.duration);
    _recordProgress(force: true);
    _keepAwake();
    notifyListeners();
  }

  /// Notes where the video is, every few seconds and whenever it stops.
  void _recordProgress({required bool force}) {
    final current = item;
    if (current == null || phase != VideoPhaseKind.ready || clock.duration <= 0) return;
    if (!force && DateTime.now().difference(_lastRecorded) < const Duration(seconds: 5)) return;
    _lastRecorded = DateTime.now();
    if (_watched > 0) {
      UsageRecorder.shared.add(UsageKind.viewing, UsageArea.video, _watched);
      _watched = 0;
    }
    store.record(current, position: clock.time, duration: clock.duration);
    // A video watched for a while, not one glanced at, tells Smart what the person likes.
    final found = detail;
    if (_learned != current.id && found != null && found.item.id == current.id && clock.time >= math.min(45, clock.duration * 0.25)) {
      _learned = current.id;
      store.learn(found);
    }
  }

  bool _awake = false;
  void _keepAwake() {
    final awake = isPlaying && _stage != VideoStage.hidden;
    if (awake == _awake) return;
    _awake = awake;
    unawaited(_channel.invokeMethod<void>('keepAwake', awake).catchError((Object _) {}));
  }

  /// The app left the front, or video mode was left for another mode.
  void leftScreen() {
    if (isPictureInPicture) return;
    if (isPlaying) pause();
  }

  // MARK: Picture in Picture

  static bool? _pipSupported;

  /// Off unless turned on in Settings: the menu item and leaving the app both follow the switch.
  /// With Censor on it never floats: the floating window would show the frames the player hides.
  bool get canPictureInPicture => VideoPreferences.pictureInPicture && !soundOnly && (_pipSupported ?? false);

  static Future<void> checkPictureInPicture() async {
    try {
      _pipSupported = await _channel.invokeMethod<bool>('pictureInPictureSupported') ?? false;
    } on Object {
      _pipSupported = false;
    }
  }

  void _armPictureInPicture() {
    final size = controller?.value.size;
    final armed = canPictureInPicture && item != null && _stage != VideoStage.hidden && isPlaying;
    unawaited(
      _channel
          .invokeMethod<void>('armPictureInPicture', {
            'armed': armed,
            'width': size == null || size.width <= 0 ? 16 : size.width.round(),
            'height': size == null || size.height <= 0 ? 9 : size.height.round(),
          })
          .catchError((Object _) {}),
    );
  }

  void togglePictureInPicture() {
    _armPictureInPicture();
    if (!canPictureInPicture) return;
    unawaited(_channel.invokeMethod<bool>('enterPictureInPicture').catchError((Object _) => false));
  }

  // MARK: Stills

  /// Whether stills can be drawn. The iOS app draws them from the video's smallest plain file; this app
  /// has no frame reader, so it uses the website's own picture sheets, and moments show as time chips without them.
  void _prepareStills(VideoDetail found, int generation) {
    if (found.storyboard == null) return;
    () async {
      final works = await previewTile(math.min(30, clock.duration / 2)) != null;
      if (generation != _generation || item?.id != found.item.id) return;
      hasPreviews = works;
      notifyListeners();
    }();
  }

  /// A still of the video at a moment, for the seek bar and the moment tiles.
  Future<VideoStill?> previewTile(double seconds) async {
    if (!seconds.isFinite) return null;
    final tile = detail?.storyboard?.tile(seconds);
    final cache = VideoThumbnailCache.shared;
    if (tile == null || cache == null) return null;
    var image = _sheets[tile.sheet];
    if (image == null) {
      final data = await cache.imageAt(tile.sheet);
      if (data == null) return null;
      try {
        final codec = await ui.instantiateImageCodec(data);
        image = (await codec.getNextFrame()).image;
        codec.dispose();
      } on Object {
        return null;
      }
      if (_sheets.length > 8) _sheets.remove(_sheets.keys.first);
      _sheets[tile.sheet] = image;
    }
    final rect = tile.rect;
    // A sheet smaller than its tiles say is scaled down the same way.
    final board = detail?.storyboard;
    final scale = board == null || board.columns * board.tileWidth <= 0 ? 1.0 : image.width / (board.columns * board.tileWidth);
    return VideoStill(image, ui.Rect.fromLTWH(rect.x * scale, rect.y * scale, rect.width * scale, rect.height * scale));
  }

  /// Playback would record nothing in Incognito Mode; the store already checks, this keeps the intent visible.
  bool get recordsHistory => !PrivacySettings.isIncognito;
}
