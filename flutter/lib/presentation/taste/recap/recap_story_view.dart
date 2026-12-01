import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/services.dart';

import '../../../core/support/l10n.dart';
import '../../../core/taste/recap_shelf.dart';
import '../../../core/taste/taste_models.dart';
import '../../../core/taste/taste_recap.dart';
import '../../../core/video/video_playback.dart';
import '../../booru/booru_feed_view.dart';
import '../../booru/booru_post_view.dart';
import '../../design/app_sheet.dart';
import '../../design/tegnal_theme.dart';
import '../../video/video_kit.dart';
import '../taste_context.dart';
import 'recap_artwork.dart';
import 'recap_pages.dart';
import 'recap_share_view.dart';
import 'recap_style.dart';

/// Opens an issue full screen over everything, as `fullScreenCover` does.
Future<void> openRecapStory(
  BuildContext context, {
  required TasteContext taste,
  required TasteRecap recap,
  required RecapPalette palette,
  required RecapArtwork artwork,
}) => Navigator.of(context, rootNavigator: true).push<void>(
  PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 380),
    reverseTransitionDuration: const Duration(milliseconds: 300),
    pageBuilder: (context, animation, secondary) => RecapScope(
      artwork: artwork,
      private: taste.booru.adultModesClosed,
      child: RecapStoryView(taste: taste, recap: recap, palette: palette),
    ),
    transitionsBuilder: (context, animation, secondary, child) => SlideTransition(
      position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
      child: child,
    ),
  ),
);

/// `RecapStoryView`: a tap-through issue. Pages advance by themselves, stop while held or
/// covered, and never run on under a screen reader, where the reader sets the pace.
class RecapStoryView extends StatefulWidget {
  const RecapStoryView({super.key, required this.taste, required this.recap, required this.palette});
  final TasteContext taste;
  final TasteRecap recap;
  final RecapPalette palette;

  @override
  State<RecapStoryView> createState() => _RecapStoryViewState();
}

class _RecapStoryViewState extends State<RecapStoryView> with TickerProviderStateMixin {
  late final List<RecapPage> _pages = RecapPage.pages(widget.recap);
  late final _progress = AnimationController(vsync: this);
  int _index = 0;
  bool _forward = true;
  bool _holding = false;
  bool _covered = false;
  double _drag = 0;

  /// How far the page has been slid sideways by a finger.
  double _swipe = 0;

  /// Carries a released slide back to rest while the next page comes in.
  late final _settle = AnimationController(vsync: this, duration: const Duration(milliseconds: 420))..addListener(_settled);
  double _settleFrom = 0;
  DateTime? _pressed;
  Offset? _pressStart;
  VelocityTracker? _tracker;

  RecapPage get _page => _pages[math.min(_index, _pages.length - 1)];

  static Duration _duration(RecapPage page) => switch (page) {
    RecapPage.cover => const Duration(milliseconds: 4500),
    RecapPage.chart || RecapPage.rhythm || RecapPage.persona => const Duration(seconds: 9),
    RecapPage.palette => const Duration(seconds: 6),
    _ => const Duration(seconds: 7),
  };

  bool get _accessible => MediaQuery.accessibleNavigationOf(context);
  bool get _playing => !_holding && !_covered && !_accessible && _index < _pages.length - 1 && _drag == 0 && _swipe == 0;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _progress.addStatusListener((status) {
      if (status == AnimationStatus.completed) _go(_index + 1);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _progress.dispose();
    _settle.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _start() {
    _progress.duration = _duration(_page);
    _sync();
  }

  /// Runs the page's timer while nothing pauses it, keeping the time already spent.
  void _sync() {
    if (!mounted) return;
    if (_playing) {
      if (!_progress.isAnimating) _progress.forward();
    } else {
      _progress.stop();
    }
  }

  void _go(int target) {
    if (target < 0 || target >= _pages.length || target == _index) return;
    HapticFeedback.selectionClick();
    setState(() {
      _forward = target > _index;
      _index = target;
    });
    _release();
    _progress
      ..stop()
      ..reset()
      ..duration = _duration(_page);
    _sync();
  }

  Future<void> _cover(Future<void> Function() action) async {
    setState(() => _covered = true);
    _sync();
    await action();
    if (!mounted) return;
    setState(() => _covered = false);
    _sync();
  }

  void _close() => Navigator.of(context).pop();

  // MARK: Gestures

  void _down(PointerDownEvent event) {
    final time = DateTime.now();
    _pressed = time;
    _pressStart = event.localPosition;
    _tracker = VelocityTracker.withKind(event.kind)..addPosition(event.timeStamp, event.localPosition);
    if (_settle.isAnimating) {
      _settle.stop();
    }
    Future<void>.delayed(const Duration(milliseconds: 180), () {
      if (mounted && _pressed == time) {
        setState(() => _holding = true);
        _sync();
      }
    });
  }

  /// Sideways, the page follows the finger and the next or previous one slides in; downward,
  /// the story pulls away and closes. The first and last pages resist being slid past. A
  /// [Listener] sees the finger whatever it starts on, so a slide that begins on a button
  /// still turns the page, as the native simultaneous gesture does.
  void _move(PointerMoveEvent event) {
    final start = _pressStart;
    if (start == null) return;
    _tracker?.addPosition(event.timeStamp, event.localPosition);
    final delta = event.localPosition - start;
    final dx = delta.dx, dy = delta.dy;
    if (_swipe == 0 && _drag == 0 && delta.distance < 14) return;
    if (_swipe == 0 && _drag == 0 && dy > 0 && dy.abs() > dx.abs()) {
      setState(() => _drag = dy);
      _sync();
      return;
    }
    if (_drag != 0) {
      setState(() => _drag = math.max(0, dy));
      return;
    }
    final blocked = (dx > 0 && _index == 0) || (dx < 0 && _index == _pages.length - 1);
    setState(() => _swipe = blocked ? dx * 0.25 : dx);
    _sync();
  }

  void _up(PointerUpEvent event, double width) {
    final start = _pressStart, pressed = _pressed;
    _tracker?.addPosition(event.timeStamp, event.localPosition);
    final velocity = _tracker?.getVelocity().pixelsPerSecond ?? Offset.zero;
    _pressed = null;
    _pressStart = null;
    _tracker = null;
    final wasHolding = _holding;
    setState(() => _holding = false);
    if (start == null || pressed == null) return _sync();
    final delta = event.localPosition - start;
    // Where the finger would have come to rest, as `predictedEndTranslation` estimates it.
    final predicted = delta + velocity * 0.25;
    if (_drag != 0) {
      if (_drag > 110 || predicted.dy > 320) return _close();
      setState(() => _drag = 0);
      return _sync();
    }
    if (_swipe != 0) {
      final target = _swipe < -width * 0.18 || predicted.dx < -width * 0.5
          ? _index + 1
          : _swipe > width * 0.18 || predicted.dx > width * 0.5
          ? _index - 1
          : _index;
      if (target != _index && target >= 0 && target < _pages.length) {
        _go(target);
      } else {
        _release();
      }
      return _sync();
    }
    final quick = DateTime.now().difference(pressed).inMilliseconds < 250;
    final moved = math.max(delta.dx.abs(), delta.dy.abs());
    if (moved < 12 && quick && !wasHolding) _go(event.localPosition.dx < width * 0.28 ? _index - 1 : _index + 1);
    _sync();
  }

  void _cancel() {
    _pressed = null;
    _pressStart = null;
    _tracker = null;
    setState(() {
      _holding = false;
      _drag = 0;
    });
    _release();
    _sync();
  }

  /// Springs a slid page back to rest, or lets it travel on with the page turn.
  void _release() {
    if (_swipe == 0) return;
    _settleFrom = _swipe;
    _settle.forward(from: 0);
  }

  void _settled() {
    final value = Curves.easeOutCubic.transform(_settle.value);
    setState(() => _swipe = _settle.isCompleted ? 0 : _settleFrom * (1 - value));
    if (_settle.isCompleted) _sync();
  }

  // MARK: Actions

  RecapActions get _actions => RecapActions(
    openWork: _openWork,
    openTag: (tag) => _search(tag.name, tag.source),
    search: _search,
    showSaved: () => _cover(
      () => showAppSheet<void>(
        context,
        grabber: true,
        builder: (context, controller) => RecapScope(
          artwork: RecapScope.of(this.context).artwork,
          private: RecapScope.of(this.context).private,
          child: RecapWorksView(
            taste: widget.taste,
            recap: widget.recap,
            palette: widget.palette,
            // Video recaps hand a tapped video back to the story, which plays it in video mode's player.
            open: widget.recap.isVideo
                ? (work) {
                    Navigator.of(context).pop();
                    _openWork(work);
                  }
                : _openWork,
          ),
        ),
      ),
    ),
    share: _share,
    replay: () => _go(0),
    close: _close,
  );

  void _share() => _cover(
    () => showAppSheet<void>(
      context,
      builder: (context, controller) => RecapShareView(recap: widget.recap, palette: widget.palette),
    ),
  );

  void _openWork(RecapWork work) {
    if (widget.recap.isSample) return;
    if (widget.recap.isVideo) {
      // Videos play in video mode's own player, under the story, so the story steps aside.
      final video = RecapScope.of(context).artwork.video(work);
      if (video == null) return;
      _close();
      Future<void>.delayed(const Duration(milliseconds: 350), () => VideoPlayback.shared.open(video));
      return;
    }
    final taste = widget.taste;
    if (widget.recap.mode == TasteMode.booru) {
      final post = RecapScope.of(context).artwork.post(work);
      if (post == null) return;
      _cover(
        () => BooruPostView.open(
          context,
          booru: taste.booru,
          post: post,
          posts: [post],
          discovery: DiscoveryContext(origin: DiscoveryOrigin.library),
        ),
      );
    } else {
      taste.comics.openThumbnail(context, work.item.id);
    }
  }

  void _search(String query, String source) {
    if (widget.recap.isSample) return;
    if (widget.recap.isVideo) {
      // A channel of the issue opens its own page in video mode.
      final name = query.replaceAll('_', ' ');
      final artwork = RecapScope.of(context).artwork;
      final person = widget.recap.saved.map((work) => artwork.video(work)?.uploader).where((person) => person?.name == name).firstOrNull;
      _close();
      Future<void>.delayed(const Duration(milliseconds: 350), () {
        if (person != null) {
          VideoRouter.shared.openPerson(person);
        } else {
          VideoRouter.shared.search(name);
        }
      });
      return;
    }
    final taste = widget.taste;
    if (widget.recap.mode == TasteMode.booru) {
      final server = taste.booru.store.servers.where((server) => server.canonicalAddress == source).firstOrNull;
      if (server == null) return;
      _cover(
        () => showAppSheet<void>(
          context,
          builder: (sheetContext, controller) => Navigator(
            onGenerateRoute: (_) => CupertinoPageRoute<void>(
              builder: (context) => BooruFeedView(booru: taste.booru, servers: [server], initialQuery: query, onBack: () => Navigator.of(sheetContext).pop()),
            ),
          ),
        ),
      );
    } else {
      taste.comics.search(context, query);
    }
  }

  // MARK: Layout

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // Android hides its bars while reading; keep the iOS clearance for the camera and home edge.
    final safe = EdgeInsets.fromLTRB(media.padding.left, math.max(media.padding.top, 62), media.padding.right, math.max(media.padding.bottom, 34));
    final palette = widget.palette;
    return CupertinoTheme(
      data: tegnalTheme(Brightness.dark),
      child: ColoredBox(
        color: palette.inkColor,
        child: Transform.translate(
          offset: Offset(0, _drag),
          child: Transform.scale(
            scale: 1 - math.min(0.08, _drag / 3000),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 600;
                final width = compact ? constraints.maxWidth : math.min(constraints.maxWidth, constraints.maxHeight * 0.62);
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    if (!compact)
                      Positioned.fill(
                        child: Opacity(opacity: 0.45, child: RecapColorField(palette: palette)),
                      ),
                    SizedBox(
                      width: width,
                      height: constraints.maxHeight,
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: _down,
                        onPointerMove: _move,
                        onPointerUp: (event) => _up(event, width),
                        onPointerCancel: (_) => _cancel(),
                        child: ClipRect(
                          child: Transform.translate(
                            offset: Offset(_swipe, 0),
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 420),
                              switchInCurve: Curves.easeOutCubic,
                              transitionBuilder: (child, animation) {
                                if (MediaQuery.disableAnimationsOf(context)) return FadeTransition(opacity: animation, child: child);
                                // The new page comes in from the side it was asked for; the leaving page
                                // goes out the other way (its animation runs in reverse).
                                final entering = child.key == ValueKey(_page);
                                final from = entering ? (_forward ? 1.0 : -1.0) : (_forward ? -1.0 : 1.0);
                                return FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: Tween(begin: Offset(from, 0), end: Offset.zero).animate(animation),
                                    child: child,
                                  ),
                                );
                              },
                              child: RecapPageView(key: ValueKey(_page), page: _page, recap: widget.recap, palette: palette, safeArea: safe, actions: _actions),
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: width, height: constraints.maxHeight, child: _chrome(safe)),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _chrome(EdgeInsets safe) {
    const white = Color(0xFFFFFFFF);
    Widget button(IconData icon, String label, VoidCallback? onTap, {Color color = white}) => Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Icon(
            icon,
            size: 17,
            color: color,
            shadows: const [Shadow(color: Color(0x59000000), blurRadius: 8)],
          ),
        ),
      ),
    );
    final last = _index == _pages.length - 1;
    // The persona page is printed on paper, so its arrows take the paper's ink.
    final arrows = _page == RecapPage.persona ? widget.palette.paperInkColor : white;
    return Padding(
      padding: EdgeInsets.only(top: safe.top),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: Row(
              children: [
                for (var position = 0; position < _pages.length; position++) ...[
                  if (position > 0) const SizedBox(width: 4),
                  Expanded(
                    child: AnimatedBuilder(
                      animation: _progress,
                      builder: (context, _) {
                        final fraction = position < _index
                            ? 1.0
                            : position > _index
                            ? 0.0
                            : (position == _pages.length - 1 ? 1.0 : _progress.value);
                        return Container(
                          height: 2.5,
                          decoration: const ShapeDecoration(color: Color(0x47FFFFFF), shape: StadiumBorder()),
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: fraction,
                            child: Container(
                              decoration: const ShapeDecoration(color: white, shape: StadiumBorder()),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 6, 0),
            child: Row(
              children: [
                Text('RECAP', style: RecapType.display(15, color: white)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    RecapFormat.title(widget.recap),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: RecapType.folio(11, color: white.withValues(alpha: 0.75)),
                  ),
                ),
                button(CupertinoIcons.square_arrow_up, L10n.text('Share'), _share),
                button(CupertinoIcons.xmark, L10n.text('Close'), _close),
              ],
            ),
          ),
          const Spacer(),
          if (_accessible || !last)
            Padding(
              padding: EdgeInsets.fromLTRB(8, 0, 8, 8 + safe.bottom),
              child: Row(
                children: [
                  const Spacer(),
                  Opacity(
                    opacity: _index == 0 ? 0.35 : 1,
                    child: button(CupertinoIcons.chevron_left, L10n.text('Previous card'), _index == 0 ? null : () => _go(_index - 1), color: arrows),
                  ),
                  button(CupertinoIcons.chevron_right, L10n.text('Next card'), () => _go(_index + 1), color: arrows),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
