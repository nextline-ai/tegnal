import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/chat/chat_capabilities.dart';
import '../../core/chat/chat_exercise_run.dart';
import '../../core/chat/chat_fixture.dart';
import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/support/l10n.dart';
import '../../core/video/video_sources.dart';
import '../../core/video/video_models.dart';
import '../../core/video/video_playback.dart';
import '../../core/video/video_store.dart';
import '../booru/booru_common.dart';
import '../design/tegnal_theme.dart';
import '../video/video_feed.dart' show VideoCard;
import '../video/video_kit.dart' show VideoText;
import '../video/video_player_view.dart' show VideoPlayerOverlay;
import '../works/artwork_grid.dart' show ArtworkCellStyle;
import 'chat_kit.dart';
import 'chat_tool_views.dart' show ChatExercisePill;

// Video mode inside the chats (`docs/features/chatbots.md` §11.2), as `ChatVideoViews.swift` has it: the `videos` tool's
// cards and a video exercise's references are video mode's own cards, found by video mode's search, and a card plays in
// video mode's own player, lent to the chat while it shows. Video mode is usable while Safe Mode is off and a video
// website is connected; otherwise these places say so quietly.

abstract final class ChatVideoSupport {
  /// Video mode's reader (the fixture's made-up videos under `TEGNAL_CHAT_VIDEO=true`).
  static VideoProviding get source => ChatFixture.videoSource ?? VideoSources.current;

  /// Video mode can be used now: Safe Mode off and a video website connected (the fixture counts as one).
  static bool usable(BooruContext booru) =>
      ChatSupports.videoUsable(safeMode: booru.adultModesClosed, videoSites: VideoStore.shared.sites.length + (ChatFixture.videoSource != null ? 1 : 0));

  /// What every chat request says the app can do now (§11.2).
  static List<String> supports(BooruContext booru) => [if (usable(booru)) ChatSupports.videos, ChatSupports.censor];

  /// The reader while video mode can be used now, else null.
  static VideoProviding? sourceIfUsable(BooruContext booru) => usable(booru) ? source : null;

  /// Plays a video in video mode's player, borrowed by the chat: video mode stops drawing it until [giveBack].
  static void play(VideoItem item, VideoProviding source) {
    final playback = VideoPlayback.shared;
    playback.source = source;
    playback.host = VideoHost.borrowed;
    playback.open(item);
  }

  /// The chat's player closed: the video stops and the player goes back to video mode, put away.
  static void giveBack() {
    final playback = VideoPlayback.shared;
    if (playback.host != VideoHost.borrowed) return;
    playback.host = VideoHost.videoMode;
    playback.close();
  }

  /// What a failed search says, in video mode's own words.
  static String message(VideoError error) => VideoText.message(error).title;

  /// Opens video mode's player over the chat; with a running exercise its pill sits on top.
  static Future<void> open(BuildContext context, {required VideoItem item, ChatExerciseRun? run, required ChatStore chat, required Color tint}) =>
      Navigator.of(context, rootNavigator: true).push<void>(
        PageRouteBuilder<void>(
          // The player is a sheet over the chat, which shows behind it (and as it is pulled down).
          opaque: false,
          transitionDuration: const Duration(milliseconds: 250),
          pageBuilder: (context, _, _) => ChatVideoPlayer(item: item, run: run, chat: chat, tint: tint),
          transitionsBuilder: (context, animation, _, child) => FadeTransition(opacity: animation, child: child),
        ),
      );
}

/// The quiet line where videos would be when video mode cannot be used now (Safe Mode, or no video website).
class ChatVideoUnavailable extends StatelessWidget {
  const ChatVideoUnavailable({super.key});

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Semantics(
      key: const Key('chat.videos.unavailable'),
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(CupertinoIcons.play_rectangle, size: 15, color: secondary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(L10n.text('chat.videos.unavailable'), style: TegnalType.style(13, color: secondary)),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 21, top: 2),
            child: Text(L10n.text('chat.videos.unavailableHint'), style: TegnalType.style(12, color: TegnalColors.tertiaryLabel.resolveFrom(context))),
          ),
        ],
      ),
    );
  }
}

/// A video search as a quiet chip, where an image exercise shows its tags.
class ChatQueryChip extends StatelessWidget {
  const ChatQueryChip({super.key, required this.query});
  final String query;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    // A chip as wide as its words, even in a column that stretches its children.
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        label: L10n.text('chat.videos.search', [query]),
        excludeSemantics: true,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: ShapeDecoration(color: ChatColors.fill.resolveFrom(context), shape: const StadiumBorder()),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(CupertinoIcons.search, size: 13, color: secondary),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  query,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(12, weight: FontWeight.w500, color: secondary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One of video mode's cards as a button that plays it.
class ChatVideoCard extends StatelessWidget {
  const ChatVideoCard({super.key, required this.item, required this.width, required this.open});
  final VideoItem item;
  final double width;
  final VoidCallback open;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: L10n.text('chat.videos.item', [item.title]),
    excludeSemantics: true,
    child: GestureDetector(
      key: const Key('chat.video.card'),
      behavior: HitTestBehavior.opaque,
      onTap: open,
      child: SizedBox(
        width: width,
        child: VideoCard(
          item: item,
          style: ArtworkCellStyle(width: width),
          previews: false,
          showsSaved: false,
        ),
      ),
    ),
  );
}

// MARK: - videos

/// The `videos` tool: a few of video mode's cards for the search, inside the conversation.
class ChatVideosStrip extends StatefulWidget {
  const ChatVideosStrip({super.key, required this.videos, required this.chat, required this.booru, required this.tint});
  final ChatVideos videos;
  final ChatStore chat;
  final BooruContext booru;
  final Color tint;

  @override
  State<ChatVideosStrip> createState() => _ChatVideosStripState();
}

class _ChatVideosStripState extends State<ChatVideosStrip> {
  List<VideoItem> _items = [];
  String? _failure;
  bool _loaded = false;
  int _search = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    if (!ChatVideoSupport.usable(widget.booru)) return;
    final generation = ++_search;
    ChatVideoSearch.search(widget.videos.query, ChatVideoSupport.source).then(
      (items) {
        if (!mounted || generation != _search) return;
        setState(() {
          _items = items;
          _loaded = true;
        });
      },
      onError: (Object error) {
        if (!mounted || generation != _search) return;
        setState(() {
          _failure = ChatVideoSupport.message(error is VideoError ? error : VideoError.unreadable);
          _loaded = true;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final width = MediaQuery.textScalerOf(context).scale(200);
    final usable = ChatVideoSupport.usable(widget.booru);
    if (usable && !_loaded && _search == 0) _load();
    return Column(
      key: const Key('chat.videos'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.videos.caption.isNotEmpty) ...[
          Row(
            children: [
              Icon(CupertinoIcons.play_rectangle, size: 16, color: secondary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  widget.videos.caption,
                  style: TegnalType.style(15, weight: FontWeight.w600, color: secondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        if (!usable)
          const ChatVideoUnavailable()
        else if (!_loaded)
          SizedBox(
            height: width * 9 / 16 + 40,
            child: const Center(child: CupertinoActivityIndicator()),
          )
        else if (_items.isEmpty)
          Text(_failure ?? L10n.text('chat.videos.none'), style: TegnalType.style(13, color: secondary))
        else
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (index, item) in _items.indexed) ...[
                  if (index > 0) const SizedBox(width: 10),
                  ChatVideoCard(
                    item: item,
                    width: width,
                    open: () => ChatVideoSupport.open(context, item: item, chat: widget.chat, tint: widget.tint),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

// MARK: - The player

/// Video mode's player over the chat. Pulling it down (anything that would make it small) closes it, and the video stops.
/// While an exercise runs, its small pill sits on top as over the picture viewer (§9.3): the clock keeps going, and Done or
/// Skip there ends the exercise and closes the player.
class ChatVideoPlayer extends StatefulWidget {
  const ChatVideoPlayer({super.key, required this.item, this.run, required this.chat, required this.tint});
  final VideoItem item;
  final ChatExerciseRun? run;
  final ChatStore chat;
  final Color tint;

  @override
  State<ChatVideoPlayer> createState() => _ChatVideoPlayerState();
}

class _ChatVideoPlayerState extends State<ChatVideoPlayer> {
  VideoPlayback get _playback => VideoPlayback.shared;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    ChatVideoSupport.play(widget.item, widget.run?.videoSource ?? ChatVideoSupport.source);
    _playback.addListener(_changed);
    widget.chat.addListener(_changed);
  }

  @override
  void dispose() {
    _playback.removeListener(_changed);
    widget.chat.removeListener(_changed);
    ChatVideoSupport.giveBack();
    super.dispose();
  }

  void _changed() {
    if (!mounted || _closing) return;
    final run = widget.run;
    final exerciseEnded = run != null && !identical(widget.chat.run, run);
    if (_playback.stage != VideoStage.full || exerciseEnded) {
      _closing = true;
      // `pop`, not `maybePop`: the player's own PopScope would only make it small (the system back gesture does that, and
      // then this closes it).
      Navigator.of(context).pop();
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final run = widget.run;
    return KeyedSubtree(
      key: const Key('chat.video.player'),
      child: Stack(
        children: [
          const Positioned.fill(child: VideoPlayerOverlay()),
          if (run != null && identical(widget.chat.run, run))
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              // Under the sheet's grabber, so neither covers the other.
              child: ChatExercisePill(
                run: run,
                chat: widget.chat,
                tint: widget.tint,
                centered: true,
                top:
                    VideoPlayerOverlay.sheetTopInset(MediaQuery.of(context)) -
                    MediaQuery.paddingOf(context).top +
                    VideoPlayerOverlay.sheetGap +
                    VideoPlayerOverlay.grabberBand +
                    10,
              ),
            ),
        ],
      ),
    );
  }
}

/// What a starting exercise searches videos with: video mode's reader for a video exercise while video mode can be used.
VideoProviding? chatExerciseVideos(BooruContext booru, ChatExercise exercise) => exercise.hasVideos ? ChatVideoSupport.sourceIfUsable(booru) : null;
