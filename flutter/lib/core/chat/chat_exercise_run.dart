import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../booru/booru_client.dart';
import '../booru/booru_models.dart';
import '../booru/booru_store.dart';
import '../booru/booru_support.dart';
import '../challenge/challenge_engine.dart';
import '../challenge/challenge_models.dart';
import '../challenge/challenge_reference.dart';
import '../support/l10n.dart';
import '../video/video_models.dart';
import 'chat_capabilities.dart';
import 'chat_models.dart';
import 'chat_store.dart';

/// An exercise running inside a conversation. The timing is Challenge Roulette's own session engine
/// ([ChallengeSessionController.preset]); the reference images are the image feed's loader with the user's servers or
/// folder, blocked tags and rating filters — or, for a video exercise (§11.2), video mode's search for the exercise's
/// query. Only the views are the chat's.
class ChatExerciseRun extends ChangeNotifier {
  ChatExerciseRun({required this.exercise, required this.threadID, required this.messageID, required this.toolID, DateTime Function()? now})
    : tags = exercise.tags,
      controller = ChallengeSessionController.preset(exercise.mission(), title: exercise.title, now: now) {
    controller.addListener(notifyListeners);
  }

  /// The conversation it belongs to.
  final String threadID;
  final String messageID;
  final String toolID;
  final ChatExercise exercise;
  final ChallengeSessionController controller;

  /// The tags searched: the exercise's own, fewer when they found nothing, or the user's edit.
  List<String> tags;
  BooruFeedLoader loader = BooruFeedLoader();
  bool searching = true;
  ChatImageSource? place;
  Timer? _ticking;
  int _search = 0;
  BooruStore? _booru;
  BooruProviding? _source;
  bool _ended = false;

  /// §11.2: the reference videos of a video exercise, from the first page of video mode's search.
  List<VideoItem> videos = [];

  /// The search failed (the website could not be read).
  VideoError? videoFailure;

  /// Video mode cannot be used now (Safe Mode, or no video website): nothing is searched.
  bool videoUnavailable = false;

  /// The video search is under way (the image search is [searching]).
  bool searchingVideos = false;
  int _videoSearch = 0;
  VideoProviding? videoSource;

  /// The task plays in Image Mode, with the character's timer over the app, instead of the chat's own picture panel.
  bool resident = false;

  /// No reference search: the pictures are Image Mode's own.
  void skipReferences() => searching = false;

  bool get isTime => exercise.kind == ChallengeGoalMode.time;

  /// The clock is stopped (time) — counts are never paused.
  bool get paused => isTime && controller.session.deadline == null && controller.session.phase == ChallengePhase.active;
  bool get goalReached => controller.session.phase == ChallengePhase.ready;
  int get count => controller.session.count;
  int remaining([DateTime? date]) => controller.seconds(date ?? controller.now());

  /// Starts the clock and the tick that moves the session to "goal reached" (the same tick the roulette's controls run).
  void begin() {
    if (isTime && controller.session.deadline == null) controller.toggleTimer();
    _ticking?.cancel();
    _ticking = Timer.periodic(const Duration(seconds: 1), (_) {
      final before = controller.session.phase;
      controller.tick();
      if (before == ChallengePhase.active && controller.session.phase == ChallengePhase.ready) _announceGoal();
      notifyListeners();
    });
  }

  void end() {
    _ended = true;
    _ticking?.cancel();
    _ticking = null;
    _search += 1;
    _videoSearch += 1;
  }

  void togglePause() => controller.toggleTimer();

  void adjust(int amount) {
    final before = controller.session.phase;
    controller.adjust(amount);
    if (before == ChallengePhase.active && controller.session.phase == ChallengePhase.ready) _announceGoal();
  }

  ChatExerciseOutcome outcome({required bool completed, DateTime? now}) {
    if (isTime) {
      return ChatExerciseOutcome(
        completed: completed,
        seconds: completed ? exercise.goalValue - controller.seconds(now ?? controller.now()) : null,
        goal: exercise.goalValue,
      );
    }
    return ChatExerciseOutcome(completed: completed, count: completed ? controller.session.count : null, goal: exercise.goalValue);
  }

  static void _announceGoal() {
    HapticFeedback.mediumImpact();
    final view = ui.PlatformDispatcher.instance.implicitView;
    if (view != null) SemanticsService.sendAnnouncement(view, L10n.text('chat.exercise.goalReached'), ui.TextDirection.ltr);
  }

  // MARK: Reference images

  void prepare({required ChatStore chat, required BooruStore booru, required BooruProviding source, VideoProviding? videos}) {
    if (exercise.hasVideos) _prepareVideos(videos);
    if (!exercise.hasImages) {
      searching = false;
      notifyListeners();
      return;
    }
    _booru = booru;
    _source = source;
    place = ChatImageSource(chat: chat, store: booru, source: source);
    refresh(fallback: true);
  }

  /// Searches again: after the image source or the tags changed.
  void refresh({required bool fallback}) {
    final place = this.place, booru = _booru;
    if (place == null || booru == null) return;
    final generation = ++_search;
    searching = true;
    notifyListeners();
    final wanted = fallback ? exercise.tags : tags;
    place.tags(wanted, store: booru, fallback: fallback).then((result) {
      if (generation != _search || _ended) return;
      final previous = loader;
      tags = result.tags;
      loader = result.loader;
      searching = false;
      if (!identical(previous, loader)) previous.dispose();
      notifyListeners();
    });
  }

  /// The first page of video mode's search for the query; no fallback (a search is one query, not tags to drop).
  void _prepareVideos(VideoProviding? provider) {
    final generation = ++_videoSearch;
    if (provider == null) {
      videoUnavailable = true;
      searchingVideos = false;
      notifyListeners();
      return;
    }
    videoSource = provider;
    searchingVideos = true;
    videoFailure = null;
    notifyListeners();
    ChatVideoSearch.search(exercise.videoQuery, provider).then(
      (items) {
        if (generation != _videoSearch || _ended) return;
        videos = items;
        searchingVideos = false;
        notifyListeners();
      },
      onError: (Object error) {
        if (generation != _videoSearch || _ended) return;
        videoFailure = error is VideoError ? error : const VideoError(VideoErrorKind.unreadable);
        searchingVideos = false;
        notifyListeners();
      },
    );
  }

  void useTags(List<String> tags) {
    this.tags = tags.where(ChatTags.atomic).take(ChatTags.maximum).toList();
    refresh(fallback: false);
  }

  void useSource({required String kind, required List<String> servers, String? folder, required ChatStore chat}) {
    final booru = _booru, source = _source;
    if (booru == null || source == null) return;
    chat.setSource(kind: kind, servers: servers, folder: folder);
    controller.source(kind: kind, servers: servers, folder: folder);
    place = ChatImageSource(chat: chat, store: booru, source: source);
    refresh(fallback: true);
  }

  Future<void> loadMore() async {
    final place = this.place, booru = _booru;
    if (place == null || booru == null || !loader.hasMore || loader.loading) return;
    await loader.load(servers: place.servers, source: place.feed, query: tags.join(' '), reset: false, onGoldRestricted: booru.recordGoldRestrictions);
    notifyListeners();
  }

  @override
  void dispose() {
    end();
    controller.removeListener(notifyListeners);
    super.dispose();
  }
}

/// Where an exercise's reference images come from: the image source last chosen for exercises, else the servers chosen in
/// image mode.
class ChatImageSource {
  factory ChatImageSource({required ChatStore chat, required BooruStore store, required BooruProviding source}) {
    final state = chat.state;
    final folder = state.folderID;
    if (state.sourceKind == 'folder' && folder != null && store.folders().any((value) => value.id == folder)) {
      return ChatImageSource._(
        kind: 'folder',
        serverIDs: state.serverIDs,
        folderID: folder,
        servers: store.servers,
        feed: ChallengeFolderSource(store: store, folderID: folder, source: source),
      );
    }
    final all = store.servers;
    final chosen = state.serverIDs.where((id) => all.any((server) => server.id == id)).toList();
    final ids = chosen.isEmpty ? [...store.selectedServerIDs] : chosen;
    return ChatImageSource._(kind: 'servers', serverIDs: ids, servers: all.where((server) => ids.contains(server.id)).toList(), feed: source);
  }

  ChatImageSource._({required this.kind, required this.serverIDs, this.folderID, required this.servers, required this.feed});
  final String kind;
  final List<String> serverIDs;
  final String? folderID;
  final List<BooruServer> servers;
  final BooruProviding feed;

  /// Searches `tags`, or with `fallback` fewer from the end when they find nothing (§4). Blocked tags and the rating
  /// filters apply exactly as in the image feed. The loader keeps its pages for More.
  Future<({List<String> tags, BooruFeedLoader loader})> tags(List<String> tags, {required BooruStore store, bool fallback = true}) async {
    if (servers.isEmpty) return (tags: tags, loader: BooruFeedLoader());
    Future<BooruFeedLoader> search(List<String> attempt) async {
      final loader = BooruFeedLoader()
        ..setBlacklists({for (final server in servers) server.id: store.filteringBlacklist(server.id)})
        ..setExcludedPostIDs(store.confirmedGoldRestrictedIDs);
      await loader.load(servers: servers, source: feed, query: attempt.join(' '), reset: true, onGoldRestricted: store.recordGoldRestrictions);
      return loader;
    }

    if (!fallback) return (tags: tags, loader: await search(tags));
    BooruFeedLoader? first;
    BooruFeedLoader? chosen;
    final found = await ChatTags.firstWithResults(tags, (attempt) async {
      final loader = await search(attempt);
      first ??= loader;
      if (loader.visiblePosts.isNotEmpty) {
        chosen = loader;
        return true;
      }
      return loader.errors.length == servers.length ? null : false;
    });
    // Nothing anywhere: the full tags' search, so its empty state or error shows.
    return (tags: found, loader: chosen ?? first ?? BooruFeedLoader());
  }
}

/// Video mode's search as the chats use it (§11.2): the first page for the query, the website's own order (Featured), at
/// most [limit] videos. Nothing is recorded in video mode's search history.
abstract final class ChatVideoSearch {
  static const limit = 12;
  static Future<List<VideoItem>> search(String query, VideoProviding source) async =>
      (await source.feed(VideoFeedRequest(scope: VideoSearchScope(query)), 1)).items.take(limit).toList();
}
