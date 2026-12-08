import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart' as vp;

import '../../core/censor/censor_settings.dart';
import '../../core/support/app_platform.dart';
import '../../core/support/l10n.dart';
import '../../core/video/video_models.dart';
import '../../core/video/video_playback.dart';
import '../../core/video/video_store.dart';
import '../booru/censor_settings_view.dart';
import '../content/feed_title_translation.dart' show FeedTitleBuilder;
import '../content/gallery_detail_view.dart' show ArtworkTagPill, artworkTagMenu;
import '../content/gallery_preview_models.dart' show ArtworkTagFold, galleryLabelInset;
import '../content/reading_queue_views.dart' show ReadingQueuePlayButton, readingQueueBarHeight;
import '../design/context_menu.dart';
import '../design/glass.dart';
import '../design/layout_metrics.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../library/folders_view.dart' show anchorOf;
import '../navigation/root_tab_view.dart';
import 'video_feed.dart';
import 'video_kit.dart';
import 'video_library_view.dart' show VideoRow;

const _white = Color(0xFFFFFFFF);

/// The picture of the playing video, sized to fit (or fill) whatever frame it is given.
///
/// It is placed as `const VideoSurface()`, and a const widget is never built again when its parent is, so it follows the
/// player itself: it is first built before the stream is ready (the picture stayed black while the sound played), and the
/// player swaps its controller for each video, picture size and retry.
class VideoSurface extends StatelessWidget {
  const VideoSurface({super.key});

  @override
  Widget build(BuildContext context) {
    final playback = VideoPlayback.shared;
    return ListenableBuilder(
      listenable: Listenable.merge([playback, ?CensorState.shared]),
      builder: (context, _) {
        // With Censor on the video's texture is never attached, so no frame is drawn while its sound plays on.
        if (playback.soundOnly) return VideoSoundOnlyCover(item: playback.item);
        final controller = playback.controller;
        return ColoredBox(
          color: const Color(0xFF000000),
          child: controller == null
              ? const SizedBox.expand()
              : ValueListenableBuilder<vp.VideoPlayerValue>(
                  valueListenable: controller,
                  builder: (context, value, _) {
                    if (!value.isInitialized) return const SizedBox.expand();
                    // A player that has not told its picture's size yet still shows it, in the film shape, rather than at 0 x 0.
                    final size = value.size.isEmpty ? const Size(16, 9) : value.size;
                    return ClipRect(
                      child: SizedBox.expand(
                        child: FittedBox(
                          fit: playback.fills ? BoxFit.cover : BoxFit.contain,
                          child: SizedBox(width: size.width, height: size.height, child: vp.VideoPlayer(controller)),
                        ),
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}

/// What the video surface shows with Censor on: the strongly blurred picture and "Sound only".
class VideoSoundOnlyCover extends StatelessWidget {
  const VideoSoundOnlyCover({super.key, required this.item});
  final VideoItem? item;

  @override
  Widget build(BuildContext context) {
    final item = this.item;
    return Semantics(
      label: L10n.text('censor.video.soundOnly'),
      container: true,
      child: ColoredBox(
        color: const Color(0xFF000000),
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            fit: StackFit.expand,
            children: [
              if (item != null)
                ExcludeSemantics(
                  child: VideoThumbnail(key: ValueKey(item.id), item: item),
                ),
              // The small player is too short for words; its blur says enough.
              if (constraints.maxHeight >= 160)
                Positioned(
                  left: 12,
                  right: 12,
                  top: constraints.maxHeight / 2 + 44,
                  child: Center(
                    child: ExcludeSemantics(
                      // An ultra-thin dark material, as iOS's badge.
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: BackdropFilter(
                          filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                          child: ColoredBox(
                            color: const Color(0x59000000),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(CupertinoIcons.speaker_2_fill, size: 13, color: _white),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      L10n.text('censor.video.soundOnly'),
                                      textAlign: TextAlign.center,
                                      style: TegnalType.style(13, color: _white),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The player, over every tab of video mode (`VideoPlayerOverlay`). It is one view in two shapes: full,
/// with the video on top and everything about it below, and small, a bar above the tabs. The picture is
/// the same widget in both, so it glides between them under the finger without a break in playback.
/// Where the picture and Up Next go on a window that splits (iOS `VideoPlayerOverlay`): the picture and its details in the
/// left column, Up Next in a column on the right.
class VideoSplitLayout {
  const VideoSplitLayout({required this.side, required this.video});

  /// Around and between the picture and the Up Next column.
  static const margin = 24.0;

  /// The Up Next column's width: 420 on a wide window, else 360.
  final double side;

  /// The picture's size (its width less the margins and the column, its height capped at 0.62 of the window's).
  final Size video;

  /// The split for a window of [window] size, or null when its class does not split (compact and medium keep one column).
  static VideoSplitLayout? of(Size window, {required bool vertical}) {
    final layoutClass = LayoutClass.ofWidth(window.width);
    if (!layoutClass.splits) return null;
    final side = layoutClass == LayoutClass.wide ? 420.0 : 360.0;
    final width = window.width - margin * 3 - side;
    final height = math.min(width * (vertical ? 4 / 5 : 9 / 16), window.height * 0.62);
    return VideoSplitLayout(side: side, video: Size(width, height));
  }
}

/// Which part of the details a [VideoPlayerDetails] shows: all in one column, or on a split window the details under the
/// picture (`main`) and Up Next beside it (`upNext`) apart.
enum VideoDetailsParts { all, main, upNext }

class VideoPlayerOverlay extends StatefulWidget {
  const VideoPlayerOverlay({super.key});

  /// The whole player is a sheet over the screen it was opened from (2026-11-30, owner): its top right under the status bar,
  /// where iOS's page sheet at full height starts, with the system sheet's rounded corners.
  static const sheetGap = 0.0;
  static const sheetRadius = 38.0;

  /// The band at the sheet's top that holds the grabber, above the picture: the grabber as iOS's system sheet draws it
  /// (measured on comics mode's work information sheet: 60 x 4, 6 under the sheet's top edge) and a clear band under it, so a
  /// finger on the grabber does not land on the picture. The handle reaches a little above the sheet too, so the whole band is
  /// 44 to touch.
  static const grabberBand = 34.0;
  static const grabberTop = 6.0;
  static const grabberSize = Size(60, 4);
  static const grabberReach = 10.0;

  /// Where the sheet's top may start: under the status bar, and on Android under the top strip the system keeps for its own
  /// swipe down (`mandatorySystemGestures`, a little taller than the status bar), or a drag that starts on the grabber would
  /// go to the system instead of the sheet.
  static double sheetTopInset(MediaQueryData media) => math.max(media.padding.top, media.systemGestureInsets.top);

  /// How wide the left edge that listens for the swipe back is.
  static const backEdge = 22.0;

  @override
  State<VideoPlayerOverlay> createState() => _VideoPlayerOverlayState();
}

class _VideoPlayerOverlayState extends State<VideoPlayerOverlay> with TickerProviderStateMixin {
  /// 0 is the full player, 1 the bar; a pull moves between them under the finger.
  late final _shape = AnimationController(vsync: this, duration: const Duration(milliseconds: 380), value: 1);

  // On a phone the screen stays upright while the full player is open, and turning the phone turns only the picture, at
  // once and without motion: from its place in the sheet straight to the whole screen. Turning the whole screen squeezed
  // every element of the sheet into the new shape, and an animated turn read as a stutter.
  static const _deviceTurn = EventChannel('work.nextline.tegnal/deviceTurn');

  /// 0 the picture in the sheet, 1 the picture turned across the whole screen.
  late final _turn = AnimationController(vsync: this, duration: const Duration(milliseconds: 420));

  /// The picture's angle when turned, and the one it swings from when the phone goes over to its other side.
  late final _spin = AnimationController(vsync: this, duration: const Duration(milliseconds: 420), value: 1);
  double _angleFrom = math.pi / 2, _angleTo = math.pi / 2;
  bool _pictureTurned = false;
  bool _heldUpright = false;
  StreamSubscription<dynamic>? _tilt;

  bool _immersed = false;

  /// Whether the full player last had the screen on its side, and whether it hid the system bars for it.
  bool? _wasSideways;
  bool _barsHiddenForSideways = false;
  Offset _miniDrag = Offset.zero;
  VideoStage _stage = VideoStage.hidden;

  VideoPlayback get _playback => VideoPlayback.shared;

  @override
  void initState() {
    super.initState();
    _playback.addListener(_changed);
    _stage = _playback.stage;
    _shape.value = _stage == VideoStage.full ? 0 : 1;
  }

  @override
  void dispose() {
    _playback.removeListener(_changed);
    if (_barsHiddenForSideways || _pictureTurned) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (_heldUpright) SystemChrome.setPreferredOrientations(const []);
    _tilt?.cancel();
    _shape.dispose();
    _turn.dispose();
    _spin.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final stage = _playback.stage;
    if (stage != _stage) {
      _stage = stage;
      if (stage == VideoStage.full) {
        _settle(0);
      } else {
        if (_immersed) _leaveImmersion();
        if (_pictureTurned) _turnPicture(false);
        _settle(1);
      }
    }
    setState(() {});
  }

  /// Settles the player's shape (0 full, 1 the bar), without motion when Reduce Motion is on.
  void _settle(double target) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _shape.value = target;
    } else {
      _shape.animateTo(target, curve: Curves.easeOutCubic);
    }
  }

  /// The grabber's tap (and its accessibility action): the player goes small at once, as a long pull down does.
  void _minimize() {
    _playback.stage = VideoStage.mini;
    _settle(1);
  }

  /// Holds the screen upright while a phone's full player is open, and listens to which way the phone is held; lets go
  /// when the player is put away. A screen already on its side (or a tablet) turns as a whole, as before.
  void _holdUpright(bool hold) {
    if (hold == _heldUpright) return;
    _heldUpright = hold;
    SystemChrome.setPreferredOrientations(hold ? const [DeviceOrientation.portraitUp] : const []);
    _tilt?.cancel();
    // A computer has no sensor that says which way it is held.
    _tilt = hold && !AppPlatform.isDesktop ? _deviceTurn.receiveBroadcastStream().listen(_tilted, onError: (Object _) {}) : null;
  }

  void _tilted(dynamic degrees) {
    if (!mounted || _playback.stage != VideoStage.full || _playback.detail?.isVertical == true) return;
    switch (degrees) {
      case 0:
        if (_pictureTurned) _turnPicture(false);
      // The phone's left side up: the picture turns the other way round, so it stands upright to the eye.
      case 90:
        _turnPicture(true, angle: -math.pi / 2);
      case 270:
        _turnPicture(true, angle: math.pi / 2);
    }
  }

  /// Turns the picture across the whole screen (hiding the system bars) or back into the sheet, at once.
  void _turnPicture(bool on, {double? angle}) {
    if (angle != null) {
      _angleFrom = angle;
      _angleTo = angle;
      _spin.value = 1;
    }
    if (on != _pictureTurned) {
      _pictureTurned = on;
      SystemChrome.setEnabledSystemUIMode(on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
      _turn.value = on ? 1 : 0;
    }
    setState(() {});
  }

  void _toggleImmersion(bool sideways) {
    // On a phone held upright a wide video turns on its own, as turning the phone would; the screen stays as it is.
    if (_heldUpright && _playback.detail?.isVertical != true) {
      _turnPicture(!_pictureTurned);
      return;
    }
    // A phone turns the screen for a wide video, as turning the device would; an upright video just fills the screen.
    if (_playback.detail?.isVertical != true || sideways) {
      final entering = !_immersed && !sideways;
      SystemChrome.setPreferredOrientations(entering ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : const []);
      SystemChrome.setEnabledSystemUIMode(entering ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
      setState(() => _immersed = entering);
    } else {
      setState(() => _immersed = !_immersed);
    }
  }

  void _leaveImmersion() {
    _immersed = false;
    SystemChrome.setPreferredOrientations(const []);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  /// A downward drag on the picture: the player follows the finger, then settles small or back to full.
  void _pulled(double distance, {required bool ended, double velocity = 0, required bool immersive, required bool sideways, required double travel}) {
    if (immersive) {
      // Full screen first steps back to the player; it does not jump straight to the bar.
      if (ended && distance > 70) _toggleImmersion(sideways);
      return;
    }
    if (!ended) {
      _shape.value = (distance / travel).clamp(0.0, 1.0);
      return;
    }
    if (distance > 130 || velocity > 260) {
      _playback.stage = VideoStage.mini;
      _settle(1);
    } else {
      _settle(0);
    }
  }

  static Rect _blend(Rect a, Rect b, double t) => Rect.lerp(a, b, t)!;

  /// The phone was turned while the player was full. On its side the picture has the whole screen, so the status bar
  /// goes away as it does with the Full Screen button; turned back upright it returns.
  void _turned(bool sideways, {required bool full}) {
    final was = _wasSideways;
    _wasSideways = sideways;
    if (was == null || was == sideways) return;
    if (full && !_immersed) {
      final hide = sideways;
      if (hide != _barsHiddenForSideways) {
        _barsHiddenForSideways = hide;
        SystemChrome.setEnabledSystemUIMode(hide ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = _playback.item;
    if (_playback.stage == VideoStage.hidden || item == null) return const SizedBox.shrink();
    // In its own small window the video is all there is to see.
    if (_playback.isPictureInPicture) return const VideoSurface();
    final media = MediaQuery.of(context);
    final size = media.size, safe = media.padding;
    final sideways = size.width > size.height && size.height < 500;
    final full = _playback.stage == VideoStage.full;
    final immersive = full && (_immersed || sideways);
    if (sideways != _wasSideways) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _turned(sideways, full: full);
      });
    }
    // A phone (not a tablet) whose full player opens upright keeps the screen upright and turns only the picture.
    final phone = size.shortestSide < 600;
    final holdUpright = full && phone && (size.width <= size.height || _heldUpright);
    if (holdUpright != _heldUpright) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _holdUpright(full && phone && (MediaQuery.sizeOf(context).width <= MediaQuery.sizeOf(context).height || _heldUpright));
      });
    }
    if (!full && _barsHiddenForSideways) {
      _barsHiddenForSideways = false;
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    final vertical = _playback.detail?.isVertical == true;
    // The sheet (not when the picture has the whole screen): its top under the status bar, then the grabber's strip, then the
    // picture in the film shape (an upright video gets more room), then the details.
    final sheetTop = immersive ? 0.0 : VideoPlayerOverlay.sheetTopInset(media) + VideoPlayerOverlay.sheetGap;
    // A wide window keeps what plays next in a column beside the picture and its details.
    final split = immersive ? null : VideoSplitLayout.of(size, vertical: vertical);
    final fullVideo = immersive
        ? Offset.zero & size
        : split != null
        ? Rect.fromLTWH(VideoSplitLayout.margin, sheetTop + VideoPlayerOverlay.grabberBand, split.video.width, split.video.height)
        : Rect.fromLTWH(
            0,
            sheetTop + VideoPlayerOverlay.grabberBand,
            size.width,
            math.min(size.width * (vertical ? 4 / 5 : 9 / 16), size.height * (vertical ? 0.6 : 0.5)),
          );
    final barWidth = math.min(size.width - 42, ReadableWidth.form.value);
    final bar = Rect.fromLTWH((size.width - barWidth) / 2, size.height - rootAccessoryBottom(context) - readingQueueBarHeight, barWidth, readingQueueBarHeight);
    final miniVideo = Rect.fromLTWH(bar.left + 14, bar.top + (bar.height - 50) / 2, 89, 50);
    final travel = math.max(1.0, size.height * 0.55);
    return CallbackShortcuts(
      bindings: full ? _keyBindings(immersive: immersive, sideways: sideways) : const {},
      // A hardware keyboard plays the video; the node takes focus only when nothing else (a text field) has it, and the keys
      // reach it only while it has it.
      child: Focus(
        autofocus: full,
        canRequestFocus: full,
        skipTraversal: true,
        debugLabel: 'video.keys',
        child: PopScope(
          // The system back gesture puts the full player away before it leaves anything else.
          canPop: !full,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop || !full) return;
            _back(immersive: immersive, sideways: sideways);
          },
          child: AnimatedBuilder(
            animation: Listenable.merge([_shape, _turn, _spin]),
            builder: (context, _) {
              final progress = _shape.value;
              final video = _blend(fullVideo, miniVideo, progress);
              // How far the picture has turned across the screen, and to which side.
              final turn = full ? Curves.easeInOutCubic.transform(_turn.value) : 0.0;
              final angle = _angleFrom + (_angleTo - _angleFrom) * Curves.easeInOutCubic.transform(_spin.value);
              // The sheet follows the finger (the picture meanwhile glides to the bar).
              final lift = progress * travel;
              // Every child is keyed: they come and go as the shape changes, and the grabber or edge under a moving finger must stay
              // the same widget or its drag is cut off.
              return Stack(
                children: [
                  if (immersive && progress < 1)
                    Positioned.fill(
                      key: const ValueKey('shade'),
                      child: IgnorePointer(
                        ignoring: !full,
                        child: ColoredBox(color: Color.fromRGBO(0, 0, 0, 1 - progress)),
                      ),
                    ),
                  if (!immersive && progress < 1) ...[
                    // The screen it was opened from shows dimmed above the sheet, and more of it as the sheet is pulled down.
                    Positioned.fill(
                      key: const ValueKey('dim'),
                      child: IgnorePointer(
                        ignoring: !full,
                        child: ColoredBox(color: Color.fromRGBO(0, 0, 0, 0.45 * (1 - progress))),
                      ),
                    ),
                    Positioned(
                      key: const ValueKey('surface'),
                      left: 0,
                      right: 0,
                      top: sheetTop + lift,
                      height: math.max(0, size.height - sheetTop),
                      child: IgnorePointer(
                        ignoring: !full,
                        child: Opacity(
                          opacity: (1 - progress * 1.2).clamp(0.0, 1.0),
                          child: const DecoratedBox(
                            key: Key('video.sheet'),
                            decoration: ShapeDecoration(
                              color: Color(0xFF000000),
                              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(VideoPlayerOverlay.sheetRadius))),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (!immersive && progress < 0.5)
                    Positioned(
                      key: const ValueKey('details'),
                      // Split: the details line up with the picture's edge (they keep their own 16 inset).
                      left: split != null ? fullVideo.left - 16 : 0,
                      width: split != null ? fullVideo.width + 32 : null,
                      right: split != null ? null : 0,
                      top: fullVideo.bottom + lift,
                      height: math.max(0, size.height - fullVideo.bottom),
                      child: IgnorePointer(
                        ignoring: !full || progress > 0,
                        child: Opacity(
                          opacity: (1 - progress * 2.2).clamp(0.0, 1.0),
                          child: CupertinoTheme(
                            data: CupertinoTheme.of(context).copyWith(brightness: Brightness.dark),
                            child: VideoPlayerDetails(item: item, parts: split != null ? VideoDetailsParts.main : VideoDetailsParts.all),
                          ),
                        ),
                      ),
                    ),
                  if (split != null && progress < 0.5)
                    Positioned(
                      key: const ValueKey('upNext'),
                      left: size.width - VideoSplitLayout.margin - split.side - 16,
                      width: split.side + 32,
                      top: fullVideo.top - 16 + lift,
                      height: math.max(0, size.height - fullVideo.top + 16),
                      child: IgnorePointer(
                        ignoring: !full || progress > 0,
                        child: Opacity(
                          opacity: (1 - progress * 2.2).clamp(0.0, 1.0),
                          child: CupertinoTheme(
                            data: CupertinoTheme.of(context).copyWith(brightness: Brightness.dark),
                            child: VideoPlayerDetails(item: item, parts: VideoDetailsParts.upNext),
                          ),
                        ),
                      ),
                    ),
                  if (progress > 0.55)
                    Positioned(
                      key: const ValueKey('bar'),
                      left: bar.left + _miniDrag.dx,
                      top: bar.top + math.max(0, _miniDrag.dy),
                      width: bar.width,
                      height: bar.height,
                      child: Opacity(
                        opacity: ((progress - 0.55) / 0.45).clamp(0.0, 1.0) * (1 - math.min(1, _miniDrag.dx.abs() / 220)),
                        child: IgnorePointer(ignoring: _playback.stage != VideoStage.mini, child: _miniBar(item, miniVideo.width)),
                      ),
                    ),
                  if (turn > 0)
                    // The rest of the player darkens as the picture swings out over it.
                    Positioned.fill(
                      key: const ValueKey('turnShade'),
                      child: IgnorePointer(child: ColoredBox(color: Color.fromRGBO(0, 0, 0, turn))),
                    ),
                  if (turn > 0)
                    _turnedPicture(item, from: video, screen: size, turn: turn, angle: angle, safe: media.viewPadding)
                  else
                    Positioned.fromRect(
                      key: const ValueKey('picture'),
                      rect: video,
                      child: IgnorePointer(
                        ignoring: !full,
                        // The picture (and its poster and controls) stays inside the sheet's rounded top, at rest and while the sheet is
                        // pulled: a full-width picture would otherwise stick out at the corners.
                        child: ClipPath(
                          clipper: _PictureClip(
                            corner: split != null ? 12 : 12 * progress,
                            sheet: immersive ? null : Rect.fromLTWH(-video.left, sheetTop + lift - video.top, size.width, size.height * 2),
                          ),
                          child: _picture(
                            item,
                            controls: full,
                            controlsOpacity: (1 - progress * 5).clamp(0.02, 1.0),
                            immersive: immersive,
                            insets: immersive ? safe : EdgeInsets.zero,
                            toggle: () => _toggleImmersion(sideways),
                            onPull: (distance, {required ended, velocity = 0}) =>
                                _pulled(distance, ended: ended, velocity: velocity, immersive: immersive, sideways: sideways, travel: travel),
                          ),
                        ),
                      ),
                    ),
                  if (!immersive && full && turn == 0) ...[
                    _grabber(sheetTop: sheetTop, lift: lift, width: size.width, travel: travel),
                    _backEdgeStrip(sheetTop: sheetTop, height: size.height, travel: travel),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// A step back: out of the turned picture or full screen, else the player goes small.
  void _back({required bool immersive, required bool sideways}) {
    if (_pictureTurned) return _turnPicture(false);
    immersive ? _toggleImmersion(sideways) : _playback.minimize();
  }

  /// The keys of a tablet's or computer's keyboard while the full player shows.
  Map<ShortcutActivator, VoidCallback> _keyBindings({required bool immersive, required bool sideways}) => {
    const SingleActivator(LogicalKeyboardKey.space): _playback.togglePlay,
    const SingleActivator(LogicalKeyboardKey.keyK): _playback.togglePlay,
    const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _playback.skip(-10),
    const SingleActivator(LogicalKeyboardKey.arrowRight): () => _playback.skip(10),
    const SingleActivator(LogicalKeyboardKey.keyM): () => _playback.isMuted = !_playback.isMuted,
    const SingleActivator(LogicalKeyboardKey.keyF): () => _toggleImmersion(sideways),
    const SingleActivator(LogicalKeyboardKey.keyN, shift: true): _playback.playNext,
    const SingleActivator(LogicalKeyboardKey.escape): () => _back(immersive: immersive, sideways: sideways),
  };

  /// The picture with its poster while loading and, over it, the controls.
  Widget _picture(
    VideoItem item, {
    required bool controls,
    double controlsOpacity = 1,
    required bool immersive,
    required EdgeInsets insets,
    required VoidCallback toggle,
    required VideoPull onPull,
  }) => Stack(
    fit: StackFit.expand,
    children: [
      const VideoSurface(),
      if (_playback.phase == VideoPhaseKind.loading) ...[VideoThumbnail(item: item), const ColoredBox(color: Color(0x59000000))],
      if (controls)
        Opacity(
          opacity: controlsOpacity,
          child: VideoControls(immersive: immersive, insets: insets, toggleImmersive: toggle, onPull: onPull),
        ),
    ],
  );

  /// The picture on its way across the screen, or there: its box grows from its place in the sheet to the screen's length
  /// by its width as it turns about its own middle, which moves to the screen's. Laid out in the turned box, so the
  /// controls inside see a wide screen; touches and drags reach them turned with it.
  Widget _turnedPicture(VideoItem item, {required Rect from, required Size screen, required double turn, required double angle, required EdgeInsets safe}) {
    final width = from.width + (screen.height - from.width) * turn;
    final height = from.height + (screen.width - from.height) * turn;
    final center = Offset.lerp(from.center, screen.center(Offset.zero), turn)!;
    final settled = _pictureTurned && _turn.value == 1;
    // The camera and the system's gesture strip are at the phone's ends, now the picture's sides.
    final side = math.max(safe.top, safe.bottom);
    return Positioned(
      key: const ValueKey('turnedPicture'),
      left: center.dx - width / 2,
      top: center.dy - height / 2,
      width: width,
      height: height,
      child: Transform.rotate(
        angle: angle * turn,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: Size(width, height),
            padding: EdgeInsets.symmetric(horizontal: side),
            viewPadding: EdgeInsets.symmetric(horizontal: side),
          ),
          child: IgnorePointer(
            ignoring: !settled,
            child: _picture(
              item,
              controls: settled,
              immersive: true,
              insets: EdgeInsets.symmetric(horizontal: side),
              toggle: () => _turnPicture(false),
              onPull: (distance, {required ended, velocity = 0}) {
                // A pull down on the turned picture brings it back into the sheet.
                if (ended && distance > 70) _turnPicture(false);
              },
            ),
          ),
        ),
      ),
    );
  }

  /// The grabber at the sheet's top edge: a drag moves the whole player with the finger and lets go small (the bar above the
  /// tabs) or back to full, as a drag down on the picture does; a tap makes it small at once. The bar opens it again. The whole
  /// band is the handle, across the full width and from just above the sheet down to the picture (44), and nothing else of
  /// the player sits in it, so a drag behaves the same wherever in the band it starts.
  Widget _grabber({required double sheetTop, required double lift, required double width, required double travel}) => Positioned(
    key: const ValueKey('grabber'),
    left: 0,
    top: sheetTop - VideoPlayerOverlay.grabberReach + lift,
    width: width,
    height: VideoPlayerOverlay.grabberReach + VideoPlayerOverlay.grabberBand,
    child: Semantics(
      key: const Key('video.sheet.grabber'),
      button: true,
      label: L10n.text('Minimize Player'),
      onTap: _minimize,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _minimize,
        onVerticalDragUpdate: (details) => _pulledBy(details.delta.dy, travel),
        onVerticalDragCancel: () => _settle(0),
        onVerticalDragEnd: (details) =>
            _pulled(_shape.value * travel, ended: true, velocity: details.velocity.pixelsPerSecond.dy, immersive: false, sideways: false, travel: travel),
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: VideoPlayerOverlay.grabberReach + VideoPlayerOverlay.grabberTop),
            child: Container(
              width: VideoPlayerOverlay.grabberSize.width,
              height: VideoPlayerOverlay.grabberSize.height,
              // White at 38 %: the system grabber's grey on a dark sheet.
              decoration: const ShapeDecoration(color: Color(0x61FFFFFF), shape: StadiumBorder()),
            ),
          ),
        ),
      ),
    ),
  );

  /// A swipe to the right from the left edge goes back to the screen the player was opened from, as a pushed screen's edge
  /// swipe does: the player follows the finger and lets go small or back to full. Only the edge listens, so the picture's
  /// sideways scrub keeps the rest of the width. (With gesture navigation the system's own back gesture takes the edge
  /// first; it puts the player away through the PopScope, the same result.)
  Widget _backEdgeStrip({required double sheetTop, required double height, required double travel}) => Positioned(
    key: const ValueKey('edge'),
    left: 0,
    top: sheetTop + VideoPlayerOverlay.grabberBand,
    width: VideoPlayerOverlay.backEdge,
    height: math.max(0, height - sheetTop - VideoPlayerOverlay.grabberBand),
    child: ExcludeSemantics(
      child: GestureDetector(
        key: const Key('video.sheet.backEdge'),
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (details) => _pulledBy(details.delta.dx, travel),
        onHorizontalDragCancel: () => _settle(0),
        onHorizontalDragEnd: (details) => _pulled(
          _shape.value * travel,
          ended: true,
          velocity: math.max(0, details.velocity.pixelsPerSecond.dx),
          immersive: false,
          sideways: false,
          travel: travel,
        ),
      ),
    ),
  );

  /// Moves the player by a drag's step, as `_pulled` does with the whole distance.
  void _pulledBy(double delta, double travel) => _shape.value = (_shape.value + delta / travel).clamp(0.0, 1.0);

  /// The small player: a bar above the tabs with the place, the size and the glass of comics mode's Up Next bar.
  Widget _miniBar(VideoItem item, double videoWidth) {
    final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final queue = VideoStore.shared.queue;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _playback.stage = VideoStage.full,
      onPanUpdate: (details) => setState(() {
        final next = _miniDrag + details.delta;
        // Up opens it; sideways or down throws it away.
        _miniDrag = next.dx.abs() > next.dy.abs() ? Offset(next.dx, 0) : Offset(0, next.dy);
      }),
      onPanEnd: (details) {
        final velocity = details.velocity.pixelsPerSecond;
        final sideways = _miniDrag.dx.abs() > _miniDrag.dy.abs();
        if (!sideways && (_miniDrag.dy < -24 || velocity.dy < -300)) {
          _playback.stage = VideoStage.full;
        } else if ((sideways && (_miniDrag.dx + velocity.dx * 0.2).abs() > 160) || (!sideways && _miniDrag.dy + velocity.dy * 0.2 > 60)) {
          _playback.close();
        }
        setState(() => _miniDrag = Offset.zero);
      },
      child: Glass.capsule(
        child: Padding(
          padding: const EdgeInsets.only(left: 14, right: 8),
          child: Row(
            children: [
              SizedBox(width: videoWidth),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TegnalType.style(15, weight: FontWeight.w600, color: label),
                    ),
                    Text(item.uploader?.name ?? VideoFormat.duration(item.duration), maxLines: 1, style: TegnalType.style(12, color: secondary)),
                  ],
                ),
              ),
              if (queue.isNotEmpty)
                // While a video plays this bar stands where Up Next was, so the list opens from here.
                VideoPress(
                  label: L10n.text('video.upNext'),
                  scale: 0.9,
                  onTap: () => VideoRouter.shared.showQueue?.call(),
                  child: Container(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    decoration: ShapeDecoration(color: label.withValues(alpha: 0.15), shape: const StadiumBorder()),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(CupertinoIcons.text_badge_plus, size: 14, color: label),
                        const SizedBox(width: 3),
                        Text(
                          '${queue.length}',
                          style: TegnalType.style(13, weight: FontWeight.w600, color: label),
                        ),
                      ],
                    ),
                  ),
                ),
              // A round button like Up Next's, ringed by how far the video has played.
              Semantics(
                button: true,
                label: L10n.text(_playback.isPlaying ? 'Pause' : 'video.play'),
                excludeSemantics: true,
                child: ReadingQueuePlayButton(
                  onTap: _playback.togglePlay,
                  color: label,
                  icon: _playback.isPlaying ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
                  ring: ListenableBuilder(
                    listenable: _playback.clock,
                    builder: (context, _) => CustomPaint(painter: _RingPainter(_playback.clock.fraction)),
                  ),
                ),
              ),
              Semantics(
                button: true,
                label: L10n.text('Close Player'),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _playback.close,
                  child: SizedBox(width: 30, height: 44, child: Icon(CupertinoIcons.xmark, size: 15, color: secondary)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The picture's outline: its own rounded corners (none at full size, the bar's as it shrinks), and, while it is in the sheet,
/// the sheet's rounded top placed where the sheet is (in the picture's own coordinates).
class _PictureClip extends CustomClipper<Path> {
  const _PictureClip({required this.corner, this.sheet});
  final double corner;
  final Rect? sheet;

  @override
  Path getClip(Size size) {
    final own = RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(corner)).getOuterPath(Offset.zero & size);
    final sheet = this.sheet;
    if (sheet == null) return own;
    final top = const RoundedSuperellipseBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(VideoPlayerOverlay.sheetRadius))).getOuterPath(sheet);
    return Path.combine(PathOperation.intersect, own, top);
  }

  @override
  bool shouldReclip(_PictureClip old) => old.corner != corner || old.sheet != sheet;
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.fraction);
  final double fraction;

  @override
  void paint(Canvas canvas, Size size) {
    if (fraction <= 0) return;
    final paint = Paint()
      ..color = VideoStyle.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    canvas.drawArc((Offset.zero & size).deflate(1.25), -math.pi / 2, 2 * math.pi * fraction, false, paint);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.fraction != fraction;
}

typedef VideoPull = void Function(double distance, {required bool ended, double velocity});

/// Everything drawn over the playing picture, and every gesture on it (`VideoControls`).
///
/// A tap shows or hides the controls. A double tap on a side skips. Holding plays at double speed
/// for as long as the finger stays. A sideways drag anywhere scrubs, with the picture of the moment
/// it would land on. A drag down puts the player away. A pinch in full screen fills or fits.
class VideoControls extends StatefulWidget {
  const VideoControls({super.key, required this.immersive, required this.insets, required this.toggleImmersive, required this.onPull});
  final bool immersive;
  final EdgeInsets insets;
  final VoidCallback toggleImmersive;
  final VideoPull onPull;

  @override
  State<VideoControls> createState() => _VideoControlsState();
}

class _VideoControlsState extends State<VideoControls> {
  bool _visible = true;
  Timer? _hide;
  double? _scrub;
  double? _panOrigin;
  Axis? _axis;
  double _panDistance = 0;
  ({int amount, int id})? _skipped;
  Timer? _skipTimer;
  bool _holding = false;
  double _rateBeforeHold = 1;
  bool _endCancelled = false;
  double? _resumeNotice;
  String? _itemID;
  bool _wasPlaying = false;
  double _scale = 1;

  VideoPlayback get _playback => VideoPlayback.shared;

  @override
  void initState() {
    super.initState();
    _playback.addListener(_changed);
    _itemID = _playback.item?.id;
    _wasPlaying = _playback.isPlaying;
    _scheduleHide();
    _announceResume(_playback.resumedFrom);
  }

  @override
  void dispose() {
    _playback.removeListener(_changed);
    _hide?.cancel();
    _skipTimer?.cancel();
    super.dispose();
  }

  double? _lastResume;

  void _changed() {
    if (!mounted) return;
    if (_playback.item?.id != _itemID) {
      _itemID = _playback.item?.id;
      _endCancelled = false;
      _show();
    }
    if (_playback.isPlaying != _wasPlaying) {
      _wasPlaying = _playback.isPlaying;
      _wasPlaying ? _scheduleHide() : _show();
    }
    if (!_playback.ended) _endCancelled = false;
    if (_playback.resumedFrom != _lastResume) _announceResume(_playback.resumedFrom);
    setState(() {});
  }

  void _show() {
    setState(() => _visible = true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (!_playback.isPlaying) return;
    _hide = Timer(const Duration(milliseconds: 3200), () {
      if (mounted && _playback.isPlaying && _scrub == null && !MediaQuery.accessibleNavigationOf(context)) setState(() => _visible = false);
    });
  }

  void _announceResume(double? position) {
    _lastResume = position;
    if (position == null || position <= 0) return;
    setState(() => _resumeNotice = position);
    Future<void>.delayed(const Duration(seconds: 5), () {
      if (mounted && _resumeNotice == position) setState(() => _resumeNotice = null);
    });
  }

  void _skip(int seconds) {
    _playback.skip(seconds.toDouble());
    HapticFeedback.lightImpact();
    // Taps in a row add up on screen: 10, 20, 30.
    final previous = _skipped;
    final total = (previous != null && previous.amount.sign == seconds.sign ? previous.amount : 0) + seconds;
    setState(() => _skipped = (amount: total, id: (previous?.id ?? 0) + 1));
    _skipTimer?.cancel();
    _skipTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _skipped = null);
    });
  }

  // MARK: Gestures

  Widget _gestureLayer(Size size) {
    Offset? doubleTapAt;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _visible ? setState(() => _visible = false) : _show(),
      onDoubleTapDown: (details) => doubleTapAt = details.localPosition,
      onDoubleTap: () {
        final x = doubleTapAt?.dx ?? size.width / 2;
        if (x < size.width * 0.36) {
          _skip(-VideoPreferences.skipSeconds);
        } else if (x > size.width * 0.64) {
          _skip(VideoPreferences.skipSeconds);
        } else {
          _playback.togglePlay();
        }
      },
      onLongPressStart: (_) {
        // Held: double speed until the finger lifts.
        if (!_playback.isPlaying || _playback.phase != VideoPhaseKind.ready || _axis != null) return;
        _rateBeforeHold = _playback.rate;
        _playback.rate = 2;
        HapticFeedback.mediumImpact();
        setState(() => _holding = true);
      },
      onLongPressEnd: (_) => _endHold(),
      onLongPressCancel: _endHold,
      onScaleStart: (details) {
        _axis = null;
        _panDistance = 0;
        _scale = 1;
      },
      onScaleUpdate: (details) {
        if (details.pointerCount > 1) {
          _scale = details.scale;
          return;
        }
        if (_holding) return;
        final delta = details.focalPointDelta;
        if (_axis == null) {
          _panDistance += delta.distance;
          if (_panDistance < 14) return;
          _axis = delta.dx.abs() > delta.dy.abs() ? Axis.horizontal : Axis.vertical;
          _translation = Offset.zero;
        }
        _translation += delta;
        if (_axis == Axis.horizontal) {
          if (_playback.phase != VideoPhaseKind.ready) return;
          if (_panOrigin == null) {
            _panOrigin = _playback.clock.time;
            _playback.isScrubbing = true;
          }
          // The whole width moves a minute and a half, or the whole video when it is shorter.
          final span = math.min(math.max(_playback.clock.duration, 1), 90);
          setState(() => _scrub = ((_panOrigin ?? 0) + _translation.dx / math.max(1, size.width) * span).clamp(0.0, _playback.clock.duration).toDouble());
        } else if (_translation.dy > 0 || !widget.immersive) {
          widget.onPull(_translation.dy, ended: false);
        }
      },
      onScaleEnd: (details) {
        if (_scale != 1) {
          if (widget.immersive) {
            if (_scale > 1.12) _playback.fills = true;
            if (_scale < 0.9) _playback.fills = false;
          }
        } else if (_axis == Axis.horizontal && _scrub != null) {
          _playback.seek(_scrub!);
        } else if (_axis == Axis.vertical) {
          widget.onPull(_translation.dy, ended: true, velocity: details.velocity.pixelsPerSecond.dy * 0.25);
        }
        setState(() => _scrub = null);
        _panOrigin = null;
        _axis = null;
        _playback.isScrubbing = false;
      },
      child: const SizedBox.expand(),
    );
  }

  Offset _translation = Offset.zero;

  void _endHold() {
    if (!_holding) return;
    _playback.rate = _rateBeforeHold;
    setState(() => _holding = false);
  }

  // MARK: Pieces

  Widget _icon(IconData icon, {double size = 18}) => SizedBox(
    width: 44,
    height: 44,
    child: Icon(icon, size: size, color: _white),
  );

  Widget _button(IconData icon, String label, VoidCallback onTap, {double size = 18}) => VideoPress(
    label: label,
    scale: 0.88,
    onTap: onTap,
    child: _icon(icon, size: size),
  );

  /// A round button over the picture: a larger glyph on a soft disc (the end card's material), 44 to touch.
  Widget _roundButton(IconData icon, String label, VoidCallback onTap) => VideoPress(
    label: label,
    scale: 0.9,
    onTap: onTap,
    child: SizedBox.square(
      dimension: 44,
      child: Center(
        child: Container(
          width: 40,
          height: 40,
          decoration: const ShapeDecoration(color: Color(0x2EFFFFFF), shape: CircleBorder()),
          child: Icon(icon, size: 19, color: _white),
        ),
      ),
    ),
  );

  /// Previous or next video: dimmed and still when there is nowhere to go.
  Widget _videoButton(IconData icon, String label, {required bool enabled, required VoidCallback onTap}) => Semantics(
    enabled: enabled,
    child: IgnorePointer(
      ignoring: !enabled,
      child: Opacity(opacity: enabled ? 1 : 0.35, child: _button(icon, label, onTap, size: 26)),
    ),
  );

  Widget _topRow() {
    final item = _playback.item;
    return Padding(
      padding: const EdgeInsets.only(left: 6, right: 6, top: 2),
      child: Row(
        children: [
          _button(CupertinoIcons.chevron_down, L10n.text(widget.immersive ? 'Exit Full Screen' : 'Minimize Player'), () {
            widget.immersive ? widget.toggleImmersive() : _playback.minimize();
          }, size: 20),
          if (widget.immersive && item != null)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TegnalType.style(15, weight: FontWeight.w600, color: _white),
                  ),
                  if (item.uploader?.name case final name?) Text(name, maxLines: 1, style: TegnalType.style(12, color: const Color(0xB3FFFFFF))),
                ],
              ),
            )
          else
            const Spacer(),
          if (_playback.peaks.isNotEmpty)
            // Straight to the next of the moments people watch again.
            _button(CupertinoIcons.sparkles, L10n.text('Jump to Most Replayed'), () {
              _playback.jumpToNextPeak();
              _show();
            }),
          Builder(
            builder: (buttonContext) => _button(CupertinoIcons.ellipsis, L10n.text('Playback Options'), () {
              _hide?.cancel();
              showVideoOptionsMenu(buttonContext).then((_) => _scheduleHide());
            }),
          ),
        ],
      ),
    );
  }

  /// Three controls, no more: the previous video, play or pause, the next video (2026-11-30, owner: skipping is a double tap
  /// on either side). A side with nowhere to go is dimmed and does nothing.
  Widget _transport() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _videoButton(
          CupertinoIcons.backward_end_fill,
          L10n.text('Previous Video'),
          enabled: _playback.trail.isNotEmpty,
          onTap: () {
            _playback.playPrevious();
            _show();
          },
        ),
        const SizedBox(width: 44),
        Opacity(
          opacity: _playback.phase == VideoPhaseKind.loading ? 0 : 1,
          child: VideoPress(
            label: L10n.text(_playback.isPlaying ? 'Pause' : 'video.play'),
            scale: 0.88,
            onTap: _playback.togglePlay,
            child: SizedBox.square(
              dimension: 72,
              child: Icon(_playback.isPlaying ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill, size: 38, color: _white),
            ),
          ),
        ),
        const SizedBox(width: 44),
        _videoButton(
          CupertinoIcons.forward_end_fill,
          L10n.text('Next Video'),
          enabled: _playback.upNext != null,
          onTap: () {
            _playback.playNext();
            _show();
          },
        ),
      ],
    );
  }

  Widget _bottomRows() => Padding(
    padding: EdgeInsets.only(left: 2, right: 2, bottom: widget.immersive ? 6 : 0),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 44,
          child: Row(
            children: [
              const SizedBox(width: 8),
              ListenableBuilder(
                listenable: _playback.clock,
                builder: (context, _) => Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: VideoFormat.duration((_scrub ?? _playback.clock.time).toInt())),
                      TextSpan(
                        text: ' / ${VideoFormat.duration(_playback.clock.duration.toInt())}',
                        style: const TextStyle(color: Color(0xA6FFFFFF)),
                      ),
                    ],
                  ),
                  style: TegnalType.style(13, weight: FontWeight.w600, color: _white).copyWith(fontFeatures: const [ui.FontFeature.tabularFigures()]),
                ),
              ),
              if (_playback.rate != 1 && !_holding) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  decoration: ShapeDecoration(
                    color: VideoStyle.accent,
                    shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(4)),
                  ),
                  child: Text(
                    '${_rateText(_playback.rate)}×',
                    style: TegnalType.style(11, weight: FontWeight.w700, color: const Color(0xFF000000)),
                  ),
                ),
              ],
              const Spacer(),
              _roundButton(
                _playback.isMuted ? CupertinoIcons.speaker_slash_fill : CupertinoIcons.speaker_2_fill,
                L10n.text(_playback.isMuted ? 'Turn Sound On' : 'Turn Sound Off'),
                () {
                  _playback.isMuted = !_playback.isMuted;
                  _show();
                },
              ),
              _roundButton(
                widget.immersive ? CupertinoIcons.arrow_down_right_arrow_up_left : CupertinoIcons.arrow_up_left_arrow_down_right,
                L10n.text(widget.immersive ? 'Exit Full Screen' : 'Full Screen'),
                widget.toggleImmersive,
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: VideoScrubber(
            // The inline player draws no hills (2026-11-30, owner), so its bar is shorter and the row above sits just over it.
            showsHeat: widget.immersive,
            scrub: _scrub,
            changed: (value) {
              _hide?.cancel();
              setState(() => _scrub = value);
              if (value == null) _scheduleHide();
            },
          ),
        ),
      ],
    ),
  );

  Widget _failure(VideoError error) {
    final message = VideoText.message(error);
    Widget capsule(String title, VoidCallback onTap, {bool prominent = false}) => VideoPress(
      onTap: onTap,
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: ShapeDecoration(color: prominent ? _white : const Color(0x2EFFFFFF), shape: const StadiumBorder()),
        alignment: Alignment.center,
        child: Text(
          title,
          style: TegnalType.style(15, weight: FontWeight.w600, color: prominent ? const Color(0xFF000000) : _white),
        ),
      ),
    );
    return ColoredBox(
      color: const Color(0xCC000000),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(message.icon, size: 28, color: const Color(0xCCFFFFFF)),
              const SizedBox(height: 10),
              Text(
                message.title,
                style: TegnalType.style(17, weight: FontWeight.w600, color: _white),
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Text(
                  message.detail,
                  textAlign: TextAlign.center,
                  style: TegnalType.style(13, color: const Color(0xBFFFFFFF)),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  capsule(L10n.text('Close'), _playback.minimize),
                  const SizedBox(width: 12),
                  capsule(L10n.text('Try Again'), _playback.retry, prominent: true),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      final insets = widget.insets;
      final failure = _playback.phase == VideoPhaseKind.failed ? _playback.failure ?? VideoError.blocked : null;
      return Stack(
        fit: StackFit.expand,
        children: [
          _gestureLayer(size),
          if (_playback.phase == VideoPhaseKind.loading || (_playback.isBuffering && _playback.isPlaying && _scrub == null))
            const IgnorePointer(
              child: Center(child: CupertinoActivityIndicator(radius: 16, color: _white)),
            ),
          if (failure != null)
            _failure(failure)
          else if (_playback.ended && _scrub == null)
            _VideoEndCard(next: _playback.upNext, cancelled: _endCancelled, cancel: () => setState(() => _endCancelled = true))
          else if (_visible) ...[
            // One even veil, so the three controls and the bar read on any picture.
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x80000000), Color(0x47000000), Color(0x47000000), Color(0x9E000000)],
                    stops: [0, 0.35, 0.6, 1],
                  ),
                ),
              ),
            ),
            Padding(
              padding: insets,
              child: Column(children: [_topRow(), const Spacer(), _bottomRows()]),
            ),
            if (_scrub == null) Center(child: _transport()),
          ] else ...[
            if (_playback.isMuted)
              Positioned(
                left: insets.left + 10,
                top: insets.top + 10,
                child: VideoPress(
                  onTap: () => _playback.isMuted = false,
                  child: Container(
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    decoration: const ShapeDecoration(color: Color(0x99000000), shape: StadiumBorder()),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(CupertinoIcons.speaker_slash_fill, size: 12, color: _white),
                        const SizedBox(width: 6),
                        Text(
                          L10n.text('Tap for Sound'),
                          style: TegnalType.style(12, weight: FontWeight.w600, color: _white),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            // A hairline of progress along the picture's bottom edge while the controls are away.
            if (!widget.immersive)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 2.5,
                child: IgnorePointer(
                  child: ListenableBuilder(
                    listenable: _playback.clock,
                    builder: (context, _) => ColoredBox(
                      color: const Color(0x33FFFFFF),
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: _playback.clock.fraction,
                        child: const ColoredBox(color: VideoStyle.accent),
                      ),
                    ),
                  ),
                ),
              ),
          ],
          if (_scrub case final scrub?)
            IgnorePointer(
              child: Center(
                child: Transform.translate(
                  offset: Offset(0, _playback.hasPreviews ? -10 : 0),
                  child: _ScrubPreview(seconds: scrub),
                ),
              ),
            ),
          if (_skipped case final skipped?) IgnorePointer(child: _skipFlash(skipped.amount, size)),
          if (_holding)
            Positioned(
              top: insets.top + 12,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Center(
                  child: Container(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: const ShapeDecoration(color: Color(0x99000000), shape: StadiumBorder()),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '2×',
                          style: TegnalType.style(15, weight: FontWeight.w700, color: _white),
                        ),
                        const SizedBox(width: 6),
                        const Icon(CupertinoIcons.forward_fill, size: 13, color: _white),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (_resumeNotice case final position? when !_playback.ended)
            Positioned(
              left: 0,
              right: 0,
              bottom: _visible ? 74 : 16,
              child: Center(
                child: Container(
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: const ShapeDecoration(color: Color(0xB3000000), shape: StadiumBorder()),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        L10n.text('Resumed at %@', [VideoFormat.duration(position.toInt())]),
                        style: TegnalType.style(13, weight: FontWeight.w500, color: _white),
                      ),
                      const SizedBox(width: 10),
                      GestureDetector(
                        onTap: () {
                          _playback.seek(0);
                          setState(() => _resumeNotice = null);
                        },
                        child: Text(
                          L10n.text('Start Over'),
                          style: TegnalType.style(13, weight: FontWeight.w700, color: VideoStyle.accent),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _skipFlash(int amount, Size size) => Align(
    alignment: amount < 0 ? Alignment.centerLeft : Alignment.centerRight,
    child: SizedBox(
      width: size.width * 0.36,
      height: size.height,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.hardEdge,
        children: [
          // A soft arc from the side that was tapped.
          Positioned(
            left: amount < 0 ? -size.width * 0.24 : null,
            right: amount < 0 ? null : -size.width * 0.24,
            top: -size.height * 0.25,
            width: size.width * 0.6,
            height: size.height * 1.5,
            child: const DecoratedBox(
              decoration: ShapeDecoration(color: Color(0x24FFFFFF), shape: OvalBorder()),
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(amount < 0 ? CupertinoIcons.backward_fill : CupertinoIcons.forward_fill, size: 22, color: _white),
              const SizedBox(height: 4),
              Text(
                L10n.text('%@ seconds', ['${amount.abs()}']),
                style: TegnalType.style(13, weight: FontWeight.w600, color: _white),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

String _rateText(double rate) {
  final text = rate.toStringAsFixed(2);
  return text.replaceFirst(RegExp(r'\.?0+$'), '');
}

/// Speed, picture size, next and previous, autoplay, repeat, fill, Picture in Picture and the sleep timer.
Future<void> showVideoOptionsMenu(BuildContext context) {
  final playback = VideoPlayback.shared;
  final heights = playback.heights;
  return showActionMenu(
    context,
    anchor: anchorOf(context),
    actions: [
      ContextMenuAction(
        title: L10n.text('Speed'),
        icon: CupertinoIcons.gauge,
        subtitle: playback.rate == 1 ? L10n.text('Normal') : '${_rateText(playback.rate)}×',
        children: [
          for (final rate in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
            ContextMenuAction(
              title: rate == 1 ? L10n.text('Normal') : '${_rateText(rate)}×',
              checked: playback.rate == rate,
              onSelected: () => playback.rate = rate,
            ),
        ],
      ),
      if (heights.isNotEmpty)
        ContextMenuAction(
          title: L10n.text('Picture Quality'),
          icon: CupertinoIcons.sparkles,
          subtitle: playback.height > 0 ? '${playback.height}p' : null,
          children: [
            ContextMenuAction(title: L10n.text('Automatic'), checked: VideoPreferences.quality == 0, onSelected: () => playback.setQuality(0)),
            for (final height in heights)
              ContextMenuAction(title: '${height}p', checked: VideoPreferences.quality == height, onSelected: () => playback.setQuality(height)),
          ],
        ),
      if (playback.upNext != null)
        ContextMenuAction(title: L10n.text('Next Video'), icon: CupertinoIcons.forward_end, startsSection: true, onSelected: playback.playNext),
      if (playback.trail.isNotEmpty)
        ContextMenuAction(
          title: L10n.text('Previous Video'),
          icon: CupertinoIcons.backward_end,
          startsSection: playback.upNext == null,
          onSelected: playback.playPrevious,
        ),
      ContextMenuAction(
        title: L10n.text('Play the Next Video'),
        icon: CupertinoIcons.play_rectangle,
        checked: VideoPreferences.autoplaysNext,
        startsSection: true,
        onSelected: () => VideoPreferences.autoplaysNext = !VideoPreferences.autoplaysNext,
      ),
      ContextMenuAction(title: L10n.text('Repeat'), icon: CupertinoIcons.repeat, checked: playback.loops, onSelected: () => playback.loops = !playback.loops),
      ContextMenuAction(
        title: L10n.text('Fill Screen'),
        icon: CupertinoIcons.arrow_up_left_arrow_down_right,
        checked: playback.fills,
        onSelected: () => playback.fills = !playback.fills,
      ),
      if (playback.canPictureInPicture)
        ContextMenuAction(
          title: L10n.text('Picture in Picture'),
          icon: CupertinoIcons.rectangle_on_rectangle,
          startsSection: true,
          onSelected: playback.togglePictureInPicture,
        ),
      if (playback.item case final item?)
        // Sharing lives here, not beside Save (2026-11-30, owner).
        ContextMenuAction(
          title: L10n.text('Share'),
          icon: CupertinoIcons.square_arrow_up,
          startsSection: true,
          onSelected: () => VideoActions.share(context, item.key),
        ),
      ContextMenuAction(
        title: L10n.text('Sleep Timer'),
        icon: playback.sleepsAt == null ? CupertinoIcons.moon_zzz : CupertinoIcons.moon_zzz_fill,
        startsSection: !playback.canPictureInPicture,
        children: [
          ContextMenuAction(title: L10n.text('Off'), checked: playback.sleepsAt == null, onSelected: () => playback.sleep(null)),
          for (final minutes in [15, 30, 60]) ContextMenuAction(title: L10n.text('%@ minutes', ['$minutes']), onSelected: () => playback.sleep(minutes)),
        ],
      ),
    ],
  );
}

/// The time under a finger on the seek bar, with the picture of that moment.
class _ScrubPreview extends StatefulWidget {
  const _ScrubPreview({required this.seconds});
  final double seconds;

  @override
  State<_ScrubPreview> createState() => _ScrubPreviewState();
}

class _ScrubPreviewState extends State<_ScrubPreview> {
  VideoStill? _still;
  int _slot = -1;

  void _load() {
    // One picture covers a few seconds; ask again only when the finger reaches the next.
    final slot = widget.seconds ~/ 4;
    if (slot == _slot) return;
    _slot = slot;
    VideoPlayback.shared.previewTile(widget.seconds).then((still) {
      if (mounted && still != null && slot == _slot) setState(() => _still = still);
    });
  }

  @override
  Widget build(BuildContext context) {
    final playback = VideoPlayback.shared;
    if (playback.hasPreviews) _load();
    final chapter = playback.detail?.chapters.lastWhere((chapter) => chapter.start <= widget.seconds, orElse: () => const VideoChapter(title: '', start: -1));
    const shadow = [Shadow(color: Color(0xCC000000), blurRadius: 4)];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (playback.hasPreviews) ...[
          Container(
            width: 176,
            height: 99,
            decoration: ShapeDecoration(
              color: const Color(0xFF000000),
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(10),
                side: const BorderSide(color: Color(0xD9FFFFFF), width: 1.5),
              ),
              shadows: const [BoxShadow(color: Color(0x80000000), blurRadius: 10, offset: Offset(0, 4))],
            ),
            child: ClipRSuperellipse(
              borderRadius: BorderRadius.circular(10),
              child: _still == null ? null : VideoStillImage(still: _still!),
            ),
          ),
          const SizedBox(height: 6),
        ],
        Text(
          VideoFormat.duration(widget.seconds.toInt()),
          style: TegnalType.style(17, weight: FontWeight.w700, color: _white).copyWith(shadows: shadow),
        ),
        if (chapter != null && chapter.start >= 0)
          Text(
            chapter.title,
            maxLines: 1,
            style: TegnalType.style(12, weight: FontWeight.w500, color: _white).copyWith(shadows: shadow),
          ),
      ],
    );
  }
}

/// A tile of a picture sheet, cropped and filling its frame.
class VideoStillImage extends StatelessWidget {
  const VideoStillImage({super.key, required this.still});
  final VideoStill still;

  @override
  // With Censor on, only a strong blur of the still.
  Widget build(BuildContext context) => CensorVeiled(CustomPaint(painter: _StillPainter(still), size: Size.infinite), sigma: 16);
}

class _StillPainter extends CustomPainter {
  _StillPainter(this.still);
  final VideoStill still;

  @override
  void paint(Canvas canvas, Size size) {
    final source = still.rect;
    final scale = math.max(size.width / source.width, size.height / source.height);
    final width = size.width / scale, height = size.height / scale;
    final cropped = Rect.fromLTWH(source.left + (source.width - width) / 2, source.top + (source.height - height) / 2, width, height);
    canvas.drawImageRect(still.image, cropped, Offset.zero & size, Paint()..filterQuality = FilterQuality.medium);
  }

  @override
  bool shouldRepaint(_StillPainter old) => old.still != still;
}

/// How the seek bar holds on to a Most Replayed moment (2026-11-30, owner): a finger that comes within [enter] of a peak's
/// mark, not moving fast, lands exactly on it; it lets go once the finger is more than [leave] away, so a spot just beside
/// a peak can still be reached by coming at it from the other side. Distances are on screen (logical pixels), not in time.
abstract final class VideoSnap {
  static const enter = 8.0;
  static const leave = 14.0;

  /// Logical pixels per second; faster than this the finger is travelling, not looking for a moment.
  static const maxSpeed = 700.0;

  /// The peak (an index into [peaks], their x positions) the finger at [x] is held on, given the one it was held on
  /// ([current]) and how fast it moves.
  static int? resolve({required double x, required List<double> peaks, int? current, required double speed}) {
    if (current != null && current >= 0 && current < peaks.length && (x - peaks[current]).abs() <= leave) return current;
    if (speed.abs() > maxSpeed || peaks.isEmpty) return null;
    var nearest = 0;
    for (var i = 1; i < peaks.length; i++) {
      if ((x - peaks[i]).abs() < (x - peaks[nearest]).abs()) nearest = i;
    }
    return (x - peaks[nearest]).abs() <= enter ? nearest : null;
  }
}

/// The seek bar: what is played and loaded, the most-watched hills above it (full screen only), the uploader's marks and the
/// Most Replayed marks on it.
class VideoScrubber extends StatefulWidget {
  const VideoScrubber({super.key, required this.scrub, required this.changed, this.showsHeat = true, this.moments});
  final double? scrub;
  final ValueChanged<double?> changed;
  final bool showsHeat;

  /// The Most Replayed moments to mark, in seconds; the player's own when left out.
  final List<double>? moments;

  @override
  State<VideoScrubber> createState() => _VideoScrubberState();
}

class _VideoScrubberState extends State<VideoScrubber> {
  DateTime _lastSeek = DateTime.fromMillisecondsSinceEpoch(0);
  int _notch = 0;

  /// The Most Replayed moment the finger is held on, and where and when the finger was last (for its speed).
  int? _snapped;
  double? _lastX;
  DateTime? _lastAt;

  VideoPlayback get _playback => VideoPlayback.shared;

  /// The moments that fall inside the playing video (a site's heat may run past a stream that ends sooner).
  List<double> get _peaks {
    final duration = _playback.clock.duration;
    return [
      for (final peak in widget.moments ?? _playback.peaks)
        if (peak >= 0 && (duration <= 0 || peak <= duration)) peak,
    ];
  }

  /// Which of the uploader's marked stretches a moment falls in, so a finger feels each mark it crosses. (A Most Replayed
  /// moment is felt when the bar catches it.)
  int _mark(double seconds) => _playback.detail?.chapters.where((chapter) => chapter.start <= seconds).length ?? 0;

  void _drag(double rawX, double width) {
    final duration = math.max(_playback.clock.duration, 1);
    final x = rawX.clamp(0.0, width);
    final now = DateTime.now();
    final elapsed = _lastAt == null ? 0 : now.difference(_lastAt!).inMicroseconds;
    final speed = _lastX == null || elapsed <= 0 ? 0.0 : (x - _lastX!) / (elapsed / 1e6);
    _lastX = x;
    _lastAt = now;
    final peaks = _peaks;
    final held = VideoSnap.resolve(x: x, peaks: [for (final peak in peaks) width * (peak / duration).clamp(0.0, 1.0)], current: _snapped, speed: speed);
    if (held != null && held != _snapped) HapticFeedback.lightImpact();
    if (held != _snapped) setState(() => _snapped = held);
    final target = held != null ? peaks[held] : (x / math.max(1, width)).clamp(0.0, 1.0) * duration;
    _playback.isScrubbing = true;
    final notch = _mark(target);
    if (notch != _notch) {
      _notch = notch;
      HapticFeedback.selectionClick();
    }
    widget.changed(target);
    // The picture follows the finger, a few times a second; the exact frame comes when it lifts.
    if (DateTime.now().difference(_lastSeek) > const Duration(milliseconds: 120)) {
      _lastSeek = DateTime.now();
      _playback.seek(target, precise: false);
    }
  }

  void _end() {
    final scrub = widget.scrub;
    if (scrub != null) _playback.seek(scrub);
    widget.changed(null);
    _playback.isScrubbing = false;
    _lastX = null;
    _lastAt = null;
    if (_snapped != null) setState(() => _snapped = null);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final time = _playback.clock.time, duration = _playback.clock.duration, skip = VideoPreferences.skipSeconds.toDouble();
      String position(double seconds) =>
          L10n.text('%1\$@ of %2\$@', [VideoFormat.duration(seconds.clamp(0, math.max(duration, 0)).toInt()), VideoFormat.duration(duration.toInt())]);
      return Semantics(
        label: L10n.text('Position'),
        value: position(time),
        // What a skip leads to, which a node that can be increased must say.
        increasedValue: position(time + skip),
        decreasedValue: position(time - skip),
        onIncrease: () => _playback.skip(VideoPreferences.skipSeconds.toDouble()),
        onDecrease: () => _playback.skip(-VideoPreferences.skipSeconds.toDouble()),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragDown: (details) => _drag(details.localPosition.dx, width),
          onHorizontalDragUpdate: (details) => _drag(details.localPosition.dx, width),
          onHorizontalDragEnd: (_) => _end(),
          onHorizontalDragCancel: _end,
          onTapUp: (details) {
            _drag(details.localPosition.dx, width);
            _end();
          },
          child: SizedBox(
            // The full width it is given (a CustomPaint has no size of its own: under a centring Column it was drawn 0 wide).
            width: width,
            // Without the hills (the inline player) the bar needs only its own touch band.
            height: widget.showsHeat ? 52 : 34,
            child: ListenableBuilder(
              listenable: _playback.clock,
              builder: (context, _) => CustomPaint(
                painter: _ScrubberPainter(
                  fraction: (widget.scrub ?? _playback.clock.time) / math.max(_playback.clock.duration, 1),
                  buffered: _playback.clock.buffered / math.max(_playback.clock.duration, 1),
                  heat: widget.showsHeat ? (_playback.detail?.heat ?? const []) : const [],
                  chapters: [for (final chapter in _playback.detail?.chapters ?? const <VideoChapter>[]) chapter.start / math.max(_playback.clock.duration, 1)],
                  peaks: [for (final peak in _peaks) peak / math.max(_playback.clock.duration, 1)],
                  snapped: _snapped,
                  dragging: widget.scrub != null,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _ScrubberPainter extends CustomPainter {
  _ScrubberPainter({
    required this.fraction,
    required this.buffered,
    required this.heat,
    required this.chapters,
    required this.peaks,
    required this.snapped,
    required this.dragging,
  });
  final double fraction;
  final double buffered;
  final List<double> heat;
  final List<double> chapters;

  /// The Most Replayed moments, as fractions of the video; [snapped] is the one the finger holds.
  final List<double> peaks;
  final int? snapped;
  final bool dragging;

  @override
  void paint(Canvas canvas, Size size) {
    final played = fraction.clamp(0.0, 1.0), loaded = buffered.clamp(0.0, 1.0);
    final track = dragging ? 7.0 : 4.0;
    final center = size.height - 13;
    final width = size.width;
    // How much each part of the video is watched again, drawn as a low hill range over the seek bar.
    if (heat.length > 1) {
      final height = dragging ? 30.0 : 18.0;
      final bottom = center - track / 2 - 3;
      final step = width / (heat.length - 1);
      Offset point(int index) => Offset(index * step, bottom - heat[index].clamp(0.0, 1.0) * height);
      final path = Path()
        ..moveTo(0, bottom)
        ..lineTo(point(0).dx, point(0).dy);
      for (var index = 1; index < heat.length; index++) {
        final previous = point(index - 1), current = point(index);
        final middle = (previous.dx + current.dx) / 2;
        path.cubicTo(middle, previous.dy, middle, current.dy, current.dx, current.dy);
      }
      path
        ..lineTo(width, bottom)
        ..close();
      canvas.drawPath(path, Paint()..color = const Color(0x38FFFFFF));
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, 0, width * played, size.height));
      canvas.drawPath(path, Paint()..color = VideoStyle.accent.withValues(alpha: 0.75));
      canvas.restore();
    }
    final radius = Radius.circular(track / 2);
    final line = Rect.fromLTWH(0, center - track / 2, width, track);
    canvas.drawRRect(RRect.fromRectAndRadius(line, radius), Paint()..color = const Color(0x47FFFFFF));
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(0, line.top, width * loaded, track), radius), Paint()..color = const Color(0x66FFFFFF));
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(0, line.top, width * played, track), radius), Paint()..color = VideoStyle.accent);
    // A gap in the bar where the uploader marked a moment.
    for (final mark in chapters) {
      canvas.drawRect(Rect.fromLTWH(width * mark.clamp(0.0, 1.0) - 1, line.top, 2, track), Paint()..color = const Color(0xB3000000));
    }
    // The Most Replayed moments: a small dot on the bar at each, the one the finger holds a little larger.
    for (var index = 0; index < peaks.length; index++) {
      final radius = index == snapped ? 4.0 : 2.5;
      final at = Offset(width * peaks[index].clamp(0.0, 1.0), center);
      canvas.drawCircle(at, radius + 1, Paint()..color = const Color(0x59000000));
      canvas.drawCircle(at, radius, Paint()..color = _white);
    }
    final knob = dragging ? 10.0 : 6.5;
    canvas.drawCircle(
      Offset(width * played, center),
      knob + 1,
      Paint()
        ..color = const Color(0x66000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
    );
    canvas.drawCircle(Offset(width * played, center), knob, Paint()..color = _white);
  }

  @override
  bool shouldRepaint(_ScrubberPainter old) =>
      old.fraction != fraction ||
      old.buffered != buffered ||
      old.dragging != dragging ||
      old.heat != heat ||
      old.chapters.length != chapters.length ||
      old.snapped != snapped ||
      !listEquals(old.peaks, peaks);
}

/// Counts down to the next video once this one ends.
class _VideoEndCard extends StatefulWidget {
  const _VideoEndCard({required this.next, required this.cancelled, required this.cancel});
  final VideoItem? next;
  final bool cancelled;
  final VoidCallback cancel;

  @override
  State<_VideoEndCard> createState() => _VideoEndCardState();
}

class _VideoEndCardState extends State<_VideoEndCard> with SingleTickerProviderStateMixin {
  static const _wait = Duration(seconds: 6);
  late final _progress = AnimationController(vsync: this, duration: _wait)..addStatusListener(_finished);

  bool get _counts => widget.next != null && VideoPreferences.autoplaysNext && !widget.cancelled;

  @override
  void initState() {
    super.initState();
    if (_counts) _progress.forward();
  }

  @override
  void didUpdateWidget(_VideoEndCard old) {
    super.didUpdateWidget(old);
    if (!_counts) _progress.stop();
  }

  void _finished(AnimationStatus status) {
    if (status == AnimationStatus.completed && _counts) VideoPlayback.shared.playNext();
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final next = widget.next;
    final playback = VideoPlayback.shared;
    return ColoredBox(
      color: const Color(0xB8000000),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (next != null) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 128,
                        child: ClipRSuperellipse(
                          borderRadius: BorderRadius.circular(8),
                          child: AspectRatio(
                            aspectRatio: 16 / 9,
                            child: VideoThumbnail(item: next),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              next.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TegnalType.style(15, weight: FontWeight.w600, color: _white),
                            ),
                            const SizedBox(height: 4),
                            Text(VideoText.byline(next), maxLines: 1, style: TegnalType.style(12, color: const Color(0xB3FFFFFF))),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ],
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  VideoPress(
                    label: L10n.text('video.replay'),
                    onTap: playback.play,
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: const ShapeDecoration(color: Color(0x2EFFFFFF), shape: CircleBorder()),
                      child: const Icon(CupertinoIcons.arrow_counterclockwise, size: 16, color: _white),
                    ),
                  ),
                  if (next != null) ...[
                    const SizedBox(width: 12),
                    VideoPress(
                      onTap: playback.playNext,
                      child: Container(
                        height: 40,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        decoration: const ShapeDecoration(color: _white, shape: StadiumBorder()),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_counts)
                              SizedBox.square(
                                dimension: 16,
                                child: AnimatedBuilder(
                                  animation: _progress,
                                  builder: (context, _) => CircularProgressRing(value: _progress.value),
                                ),
                              )
                            else
                              const Icon(CupertinoIcons.forward_end_fill, size: 15, color: Color(0xFF000000)),
                            const SizedBox(width: 8),
                            Text(
                              L10n.text('Play Next'),
                              style: TegnalType.style(15, weight: FontWeight.w600, color: const Color(0xFF000000)),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_counts) ...[
                      const SizedBox(width: 12),
                      GestureDetector(
                        onTap: widget.cancel,
                        child: Text(
                          L10n.text('Cancel'),
                          style: TegnalType.style(15, weight: FontWeight.w500, color: const Color(0xD9FFFFFF)),
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A thin black ring filling as a countdown runs.
class CircularProgressRing extends StatelessWidget {
  const CircularProgressRing({super.key, required this.value});
  final double value;

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _CountdownPainter(value));
}

class _CountdownPainter extends CustomPainter {
  _CountdownPainter(this.value);
  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1.25);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    canvas.drawArc(rect, 0, 2 * math.pi, false, paint..color = const Color(0x33000000));
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * value,
      false,
      paint
        ..color = const Color(0xFF000000)
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_CountdownPainter old) => old.value != value;
}

/// Everything about the playing video, under the picture, laid out as Work Information lays out a
/// work: what it is and who posted it, one row of actions, then a headed section for each kind of
/// thing: its most-watched moments, who is in it, its categories and tags, and what plays next.
class VideoPlayerDetails extends StatefulWidget {
  const VideoPlayerDetails({super.key, required this.item, this.parts = VideoDetailsParts.all});
  final VideoItem item;

  /// All of it in one column, or on a split window the details under the picture and Up Next beside it apart.
  final VideoDetailsParts parts;

  /// A long list of tags shows this many until asked for the rest.
  static const foldedTags = 12;

  /// Buttons beside Save (Download joins here).
  static List<Widget> Function(BuildContext context, VideoItem item) extraActions = (context, item) => const [];

  @override
  State<VideoPlayerDetails> createState() => _VideoPlayerDetailsState();
}

class _VideoPlayerDetailsState extends State<VideoPlayerDetails> {
  bool _expanded = false;

  /// The original title in place of its translation, after a tap on it.
  bool _showsOriginal = false;
  bool _allTags = false;
  final _scroll = ScrollController();
  VideoStore get _store => VideoStore.shared;
  VideoPlayback get _playback => VideoPlayback.shared;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
  }

  @override
  void didUpdateWidget(VideoPlayerDetails old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) {
      _expanded = false;
      _showsOriginal = false;
      _allTags = false;
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// A headed group, as Work Information heads its own.
  Widget _section(String title, Widget body, {Widget? trailing}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(left: galleryLabelInset),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(L10n.text(title), style: TegnalType.style(17, weight: FontWeight.w600)),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
      const SizedBox(height: 6),
      body,
    ],
  );

  String _meta(VideoDetail? detail) {
    final item = widget.item;
    return [
      if (item.views case final views?) VideoText.views(views),
      if (detail?.item.rating ?? item.rating case final rating?) L10n.text('%@%% liked', ['$rating']),
      if (detail?.uploaded case final date?) VideoText.relative(date.millisecondsSinceEpoch / 1000) else ?item.added,
    ].join(' · ');
  }

  Widget _pill(String title, Color color, VoidCallback open, {VideoTopic? topic}) => ArtworkTagPill(
    color: color,
    starred: topic != null && _store.isTopicSaved(topic),
    onTap: open,
    menu: topic == null ? null : () => artworkTagMenu(copy: topic.name, saved: _store.isTopicSaved(topic), save: () => _store.toggleTopic(topic)),
    child: Text(title),
  );

  Widget _uploader(VideoPerson person) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: galleryLabelInset),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => VideoRouter.shared.openPerson(person),
              child: Row(
                children: [
                  VideoAvatar(person: person, size: 36),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                person.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TegnalType.style(15, weight: FontWeight.w600),
                              ),
                            ),
                            if (person.verified) ...[
                              const SizedBox(width: 4),
                              Icon(CupertinoIcons.checkmark_seal_fill, size: 12, color: SystemColors.blue.resolveFrom(context)),
                            ],
                          ],
                        ),
                        Text(
                          person.subscribers == null ? VideoText.kind(person.kind) : L10n.text('%@ subscribers', [person.subscribers!]),
                          maxLines: 1,
                          style: TegnalType.style(12, color: secondary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          VideoFollowButton(person: person, following: _store.isFollowing(person), showsIcon: false),
        ],
      ),
    );
  }

  /// Saving is the one thing most people do here; keeping the file sits beside it, as tall. Sharing, speed, quality and the
  /// rest are the picture's own menu.
  Widget _actions() {
    final item = widget.item;
    final saved = _store.isSaved(item);
    final tint = TegnalColors.tint.resolveFrom(context);
    Widget bordered(Widget child) => Container(
      height: 50,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: ShapeDecoration(
        color: tint.withValues(alpha: 0.15),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(14)),
      ),
      alignment: Alignment.center,
      child: child,
    );
    return Row(
      children: [
        Expanded(
          child: Builder(
            builder: (buttonContext) => GestureDetector(
              onTap: () => VideoActions.toggleSaved(context, item),
              onLongPress: () => showContextMenu(
                buttonContext,
                anchor: anchorOf(buttonContext),
                child: SizedBox.fromSize(size: anchorOf(buttonContext).size, child: bordered(const SizedBox())),
                actions: [
                  ContextMenuAction(title: L10n.text('Save to Folder'), icon: CupertinoIcons.folder, onSelected: () => VideoActions.pickFolder(context, item)),
                ],
              ),
              child: bordered(
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(saved ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark, size: 18, color: tint),
                    const SizedBox(width: 6),
                    Text(
                      L10n.text(saved ? 'video.saved' : 'Save'),
                      style: TegnalType.style(17, weight: FontWeight.w600, color: tint),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        for (final extra in VideoPlayerDetails.extraActions(context, item)) ...[const SizedBox(width: 10), extra],
      ],
    );
  }

  /// The most-watched moments, or the ones the uploader named, each as a picture to jump to.
  Widget _moments(VideoDetail detail) {
    final chapters = detail.chapters;
    final tiles = chapters.isEmpty
        ? [for (final peak in _playback.peaks) _MomentTile(seconds: math.max(0, peak - 3))]
        : [for (final chapter in chapters) _MomentTile(seconds: chapter.start.toDouble(), title: chapter.title)];
    return _section(
      chapters.isEmpty ? 'Most Replayed' : 'Moments',
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, tile) in tiles.indexed) ...[if (index > 0) const SizedBox(width: 10), tile],
          ],
        ),
      ),
    );
  }

  Widget _tags(List<String> all) {
    final fold = ArtworkTagFold(count: all.length, limit: VideoPlayerDetails.foldedTags);
    final shown = _allTags || !fold.folds ? all : all.take(fold.shown).toList();
    final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return _section(
      'Tags',
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final tag in shown)
            _pill(
              tag,
              label,
              () => VideoRouter.shared.search(tag),
              topic: VideoTopic(kind: VideoTopicKind.tag, name: tag),
            ),
          if (fold.folds)
            ArtworkTagPill(
              color: secondary,
              onTap: () => setState(() => _allTags = !_allTags),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_allTags ? L10n.text('Show Less') : L10n.text('Show %@ More', ['${fold.hidden}'])),
                  const SizedBox(width: 4),
                  Icon(_allTags ? CupertinoIcons.chevron_up : CupertinoIcons.chevron_down, size: 12, color: secondary),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _upNext() {
    final item = widget.item;
    final queue = _store.queue.where((other) => other.id != item.id).toList();
    final related = _playback.related;
    if (queue.isEmpty && related.isEmpty) return const SizedBox.shrink();
    final tint = TegnalColors.tint.resolveFrom(context);
    Widget row(VideoItem listed, {required bool queued}) => Builder(
      builder: (rowContext) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _playback.open(listed),
        onLongPress: () => showContextMenu(
          rowContext,
          anchor: anchorOf(rowContext),
          child: SizedBox.fromSize(
            size: anchorOf(rowContext).size,
            child: VideoRow(item: listed),
          ),
          actions: videoItemMenu(rowContext, listed),
        ),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: VideoRow(item: listed, subtitle: queued ? [L10n.text('In Up Next'), ?listed.uploader?.name].join(' · ') : null),
        ),
      ),
    );
    return _section(
      'video.upNext',
      Column(children: [for (final listed in queue) row(listed, queued: true), for (final listed in related) row(listed, queued: false)]),
      trailing: queue.isEmpty
          ? null
          : GestureDetector(
              // The whole list, to reorder or clear.
              onTap: () => VideoRouter.shared.showQueue?.call(),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    L10n.text('video.upNextCount', ['${queue.length}']),
                    style: TegnalType.style(15, weight: FontWeight.w500, color: tint),
                  ),
                  const SizedBox(width: 3),
                  Icon(CupertinoIcons.chevron_right, size: 11, color: tint),
                ],
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _playback,
    builder: (context, _) {
      final detail = _playback.detail;
      final item = widget.item;
      final uploader = detail?.item.uploader ?? item.uploader;
      final tint = TegnalColors.tint.resolveFrom(context);
      final placeholder = TegnalColors.coverPlaceholder.resolveFrom(context);
      const gap = SizedBox(height: 22);
      return ColoredBox(
        color: TegnalColors.background.resolveFrom(context),
        child: ListView(
          controller: _scroll,
          padding: EdgeInsets.fromLTRB(16, 16, 16, 28 + MediaQuery.paddingOf(context).bottom),
          children: [
            if (widget.parts != VideoDetailsParts.upNext) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: galleryLabelInset),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // With list titles translated, the translation shows first; a tap shows the original, in full.
                    FeedTitleBuilder(
                      title: item.title,
                      video: true,
                      builder: (context, translated) {
                        final hasTranslation = translated != item.title;
                        return GestureDetector(
                          onTap: () => setState(() {
                            if (hasTranslation) _showsOriginal = !_showsOriginal;
                            _expanded = !_expanded;
                          }),
                          child: Text(
                            hasTranslation && !_showsOriginal ? translated : item.title,
                            key: const Key('video.title'),
                            maxLines: _expanded ? null : 2,
                            overflow: _expanded ? null : TextOverflow.ellipsis,
                            style: TegnalType.style(20, weight: FontWeight.w700),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 6),
                    Text(_meta(detail), style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              if (uploader != null) ...[_uploader(uploader), const SizedBox(height: 14)],
              _actions(),
              if (detail != null) ...[
                if (_playback.peaks.isNotEmpty || detail.chapters.isNotEmpty) ...[gap, _moments(detail)],
                if (detail.performers.isNotEmpty) ...[
                  gap,
                  _section(
                    'video.cast',
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [for (final person in detail.performers) _pill(person.name, tint, () => VideoRouter.shared.openPerson(person))],
                    ),
                  ),
                ],
                if (detail.categories.isNotEmpty) ...[
                  gap,
                  _section(
                    'Categories',
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final category in detail.categories)
                          _pill(
                            category.name,
                            tint,
                            () => VideoRouter.shared.openCategory(category),
                            topic: VideoTopic(kind: VideoTopicKind.category, name: category.name, ref: category.id),
                          ),
                      ],
                    ),
                  ),
                ],
                if (detail.tags.isNotEmpty) ...[gap, _tags(detail.tags)],
              ] else if (_playback.phase == VideoPhaseKind.loading) ...[
                gap,
                Container(
                  width: 120,
                  height: 16,
                  decoration: ShapeDecoration(
                    color: placeholder,
                    shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(5)),
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  height: 36,
                  decoration: ShapeDecoration(color: placeholder, shape: const StadiumBorder()),
                ),
              ],
            ],
            if (widget.parts == VideoDetailsParts.all) gap,
            if (widget.parts != VideoDetailsParts.main) _upNext(),
          ],
        ),
      );
    },
  );
}

/// A moment of the video as a small picture with its time; a tap goes there.
class _MomentTile extends StatefulWidget {
  const _MomentTile({required this.seconds, this.title});
  final double seconds;
  final String? title;

  @override
  State<_MomentTile> createState() => _MomentTileState();
}

class _MomentTileState extends State<_MomentTile> {
  VideoStill? _still;
  String? _loadedFor;

  void _load() {
    final playback = VideoPlayback.shared;
    final key = '${playback.item?.id}:${widget.seconds.toInt()}:${playback.hasPreviews}';
    if (key == _loadedFor || !playback.hasPreviews) return;
    _loadedFor = key;
    playback.previewTile(widget.seconds).then((still) {
      if (mounted && _loadedFor == key) setState(() => _still = still);
    });
  }

  @override
  Widget build(BuildContext context) {
    final playback = VideoPlayback.shared;
    _load();
    final time = VideoFormat.duration(widget.seconds.toInt());
    final label = TegnalColors.label.resolveFrom(context);
    return Semantics(
      button: true,
      label: widget.title ?? L10n.text('Most Replayed'),
      value: time,
      excludeSemantics: true,
      child: VideoPress(
        onTap: () {
          playback.seek(widget.seconds);
          if (!playback.isPlaying) playback.play();
        },
        child: playback.hasPreviews
            ? SizedBox(
                width: 132,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRSuperellipse(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox(
                        width: 132,
                        height: 74,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(color: TegnalColors.coverPlaceholder.resolveFrom(context)),
                            if (_still case final still?) VideoStillImage(still: still),
                            Positioned(left: 5, bottom: 5, child: VideoBadge(parts: [time])),
                          ],
                        ),
                      ),
                    ),
                    if (widget.title case final title?) ...[
                      const SizedBox(height: 5),
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TegnalType.style(12, weight: FontWeight.w500, color: label),
                      ),
                    ],
                  ],
                ),
              )
            // No pictures for this video: the time alone, as a chip.
            : Container(
                height: 38,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: ShapeDecoration(color: TegnalColors.coverPlaceholder.resolveFrom(context), shape: const StadiumBorder()),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      time,
                      style: TegnalType.style(15, weight: FontWeight.w600, color: label),
                    ),
                    if (widget.title case final title?) ...[
                      const SizedBox(width: 6),
                      Text(title, maxLines: 1, style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                    ],
                  ],
                ),
              ),
      ),
    );
  }
}
