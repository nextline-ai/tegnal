import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';

import 'image_translation.dart';

/// One step of a page's reading, sent by the Kotlin side as it goes (`ReaderTranslationStep`): the text blocks the
/// detector found (top-left fractions of the page), then each block's regions as soon as the block is read.
sealed class TranslationStep {
  const TranslationStep();
  const factory TranslationStep.blocks(List<Rect> blocks, {bool light}) = TranslationBlocksFound;
  const factory TranslationStep.read(List<TranslatedRegion> regions) = TranslationBlockRead;
}

final class TranslationBlocksFound extends TranslationStep {
  const TranslationBlocksFound(this.blocks, {this.light = false});
  final List<Rect> blocks;

  /// A hot or power-saving phone: the skeleton does not loop.
  final bool light;
}

final class TranslationBlockRead extends TranslationStep {
  const TranslationBlockRead(this.regions);
  final List<TranslatedRegion> regions;
}

/// A page on its way to AI translation, shown as it goes instead of all at once at the end (`ReaderTranslationProgress`,
/// docs/features/translation-skeleton.md). The steps are separate, so each shows as soon as it is done:
/// 1. the detector found the text blocks: each block lights up with a turning glow, in reading order;
/// 2. a block is read: its lettering is painted out and shimmering lines wait where the translation goes;
/// 3. the translation came: the lines and glow fade away as the text fades in, balloon by balloon.
@immutable
class ReaderTranslationProgress {
  const ReaderTranslationProgress({this.blocks = const [], this.read = const [], this.translating = false, this.rightToLeft = false, this.light = false});

  /// The text blocks the detector found, in reading order (top-left fractions of the page).
  final List<Rect> blocks;

  /// Blocks read so far, each set where its lettering was.
  final List<TranslatedRegion> read;

  /// The lines went to the translator: [read] is now exactly the balloons that will be translated, and blocks outside
  /// them (sound effects kept as drawn, text already in the reader's language) let go of their glow.
  final bool translating;
  final bool rightToLeft;

  /// A hot or power-saving phone (the Kotlin side's `isLight`): nothing loops.
  final bool light;

  ReaderTranslationProgress copyWith({List<Rect>? blocks, List<TranslatedRegion>? read, bool? translating, bool? light}) => ReaderTranslationProgress(
    blocks: blocks ?? this.blocks,
    read: read ?? this.read,
    translating: translating ?? this.translating,
    rightToLeft: rightToLeft,
    light: light ?? this.light,
  );

  /// The blocks that keep their glow: all of them until the lines go out, then only those the balloons being translated
  /// overlap.
  List<Rect> get glowing => translating
      ? [
          for (final block in blocks)
            if (read.any((region) => region.bounds.overlaps(block))) block,
        ]
      : blocks;

  @override
  bool operator ==(Object other) =>
      other is ReaderTranslationProgress &&
      listEquals(other.blocks, blocks) &&
      listEquals(other.read, read) &&
      other.translating == translating &&
      other.rightToLeft == rightToLeft &&
      other.light == light;

  @override
  int get hashCode => Object.hash(Object.hashAll(blocks), Object.hashAll(read), translating, rightToLeft, light);

  /// Blocks in reading order (`ComicTextReader.ordered`): rows from the top, each row right to left or left to right.
  static List<Rect> ordered(List<Rect> blocks, {bool rightToLeft = true}) {
    final waiting = [...blocks]..sort((a, b) => a.top.compareTo(b.top));
    final ordered = <Rect>[];
    while (waiting.isNotEmpty) {
      final first = waiting.first;
      final row = waiting.takeWhile((block) => block.top <= first.center.dy).toList();
      row.sort((a, b) => rightToLeft ? b.center.dx.compareTo(a.center.dx) : a.center.dx.compareTo(b.center.dx));
      ordered.addAll(row);
      waiting.removeRange(0, row.length);
    }
    return ordered;
  }
}

extension on TranslatedRegion {
  Rect get bounds => Rect.fromLTWH(left, top, width, height);
}

/// Bars standing in for the translation's lines in [label] (`TranslationSkeletonView.lines`): as tall as a line of the
/// original lettering where that was measured, as many as fit (at most five), widths varied like set text, centred.
List<Rect> translationSkeletonLines(Rect label, {double? characterHeight}) {
  if (label.width <= 2 || label.height <= 2) return const [];
  final barHeight = math.max(4.0, math.min(label.height * 0.5, math.min((characterHeight ?? label.height * 0.2) * 0.55, 14.0)));
  final gap = barHeight * 0.85;
  final count = ((label.height * 0.8 + gap) / (barHeight + gap)).floor().clamp(1, 5);
  const widths = [0.92, 0.74, 0.86, 0.66, 0.8];
  final total = count * barHeight + (count - 1) * gap;
  final top = label.center.dy - total / 2;
  final usable = label.width * 0.86;
  return [
    for (var index = 0; index < count; index++)
      () {
        final share = count == 1 ? 0.8 : (index == count - 1 ? 0.55 : widths[index % widths.length]);
        final width = math.max(barHeight * 2, usable * share);
        return Rect.fromLTWH(label.center.dx - width / 2, top + index * (barHeight + gap), width, barHeight);
      }(),
  ];
}

/// Seconds on an overlay's one clock: an [AnimationController] runs it from 0 to 1 over [span].
const _span = 24 * 60 * 60;
double _seconds(double value) => value * _span;
double _unit(double value) => value.clamp(0.0, 1.0);

/// How far a transition of [duration] seconds that began at [begin] has come, at [now].
double _through(double now, double begin, double duration) => duration <= 0 ? (now >= begin ? 1 : 0) : _unit((now - begin) / duration);

/// A spring settling from 0 to 1 (damping 14, stiffness 100, as Core Animation's spring the iOS app uses), at [time] s.
double _spring(double time) {
  if (time <= 0) return 0;
  const omega = 10.0, zeta = 0.7;
  final damped = omega * math.sqrt(1 - zeta * zeta);
  return 1 - math.exp(-zeta * omega * time) * (math.cos(damped * time) + zeta * omega / damped * math.sin(damped * time));
}

/// A value read off the overlay's clock: what a transition is at the clock's time (driven, so no widget rebuilds).
class _ClockValue extends Animatable<double> {
  const _ClockValue(this.value);
  final double Function(double seconds) value;
  @override
  double transform(double t) => value(_seconds(t));
}

class _ClockOffset extends Animatable<Offset> {
  const _ClockOffset(this.value);
  final Offset Function(double seconds) value;
  @override
  Offset transform(double t) => value(_seconds(t));
}

/// The translation fading in over its skeleton, balloon by balloon in reading order (`revealTranslation`): each label
/// fades in over 0.45 s and settles 5 points up, 60 ms after the one before (at most 0.6 s). Patches are not faded:
/// the skeleton painted the same lettering out already, and fading them would let the original show through.
class TranslationReveal {
  const TranslationReveal(this.clock, this.start, {required this.moves});
  final Animation<double> clock;
  final double start;
  final bool moves;

  double _begin(int index) => start + math.min(0.6, index * 0.06);

  Animation<double> opacity(int index) => clock.drive(_ClockValue((now) => Curves.easeOut.transform(_through(now, _begin(index), 0.45))));

  /// The settle, as a fraction of the label's [height] for a [SlideTransition].
  Animation<Offset> offset(int index, double height) =>
      clock.drive(_ClockOffset((now) => moves && height > 0 ? Offset(0, 5 / height * (1 - _spring(math.max(0, now - _begin(index))))) : Offset.zero));

  Widget wrap(int index, double height, Widget child) => FadeTransition(
    opacity: opacity(index),
    child: moves ? SlideTransition(position: offset(index, height), child: child) : child,
  );
}

class _Glow {
  _Glow(this.rect, this.born, this.order);
  final Rect rect;
  final double born;
  final int order;
  double? died;
}

class _Piece {
  _Piece(this.region, this.born);
  final TranslatedRegion region;
  final double born;
  double? died;
  Size? _laidOut;
  List<Rect> _lines = const [];

  Rect get label => region.placement ?? region.bounds;

  List<Rect> lines(Size size) {
    if (_laidOut != size) {
      _laidOut = size;
      final frame = Rect.fromLTWH(label.left * size.width, label.top * size.height, label.width * size.width, label.height * size.height);
      _lines = translationSkeletonLines(frame, characterHeight: region.characterHeight == null ? null : region.characterHeight! * size.height);
    }
    return _lines;
  }
}

String _key(Rect rect) => '${rect.left.toStringAsFixed(4)},${rect.top.toStringAsFixed(4)},${rect.width.toStringAsFixed(4)},${rect.height.toStringAsFixed(4)}';

/// A page's translation, and its skeleton while it is on its way (`TranslationSkeletonView` and the reveal in
/// `PageScrollView`), laid over the page so it zooms and pans with it. One clock (an [AnimationController]) drives
/// everything that moves and two painters draw it, in a [RepaintBoundary] of its own; state changes only per step, and
/// with Reduce Motion or a hot or power-saving phone nothing loops and the clock stops once the crossfades are done.
class ReaderTranslationOverlay extends StatefulWidget {
  const ReaderTranslationOverlay({super.key, required this.regions, this.style = const TranslationStyle(), this.progress});
  final List<TranslatedRegion> regions;
  final TranslationStyle style;

  /// The page's translation on its way, null when none is.
  final ReaderTranslationProgress? progress;

  @override
  State<ReaderTranslationOverlay> createState() => ReaderTranslationOverlayState();
}

class ReaderTranslationOverlayState extends State<ReaderTranslationOverlay> with SingleTickerProviderStateMixin {
  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: const Duration(seconds: _span),
  )..addListener(_tick);
  final _glows = <String, _Glow>{};
  final _pieces = <String, _Piece>{};
  ReaderTranslationProgress _progress = const ReaderTranslationProgress();

  /// When the skeleton began fading out (then goes), null while it shows.
  double? _exit;
  TranslationReveal? _reveal;

  /// Until when something that does not loop still changes, and until when the translation still fades in.
  double _settle = 0;
  double _revealUntil = 0;
  bool _reduceMotion = false;

  double get _now => _seconds(_clock.value);
  bool get _moves => !_reduceMotion && !_progress.light;

  /// Whether a skeleton shows: a translation arriving now fades in rather than appearing at once.
  bool get _showing => _glows.isNotEmpty || _pieces.isNotEmpty;

  @visibleForTesting
  int get glowingBlocks => _glows.values.where((glow) => glow.died == null).length;
  @visibleForTesting
  int get waitingBalloons => _pieces.values.where((piece) => piece.died == null).length;
  @visibleForTesting
  bool get isShowing => _showing && _exit == null;
  @visibleForTesting
  bool get reveals => _reveal != null;
  @visibleForTesting
  bool get isTicking => _clock.isAnimating;

  @override
  void initState() {
    super.initState();
    if (widget.progress case final progress?) _apply(progress, animated: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  @override
  void didUpdateWidget(ReaderTranslationOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    final now = _now;
    // A translation that comes while its skeleton shows fades in balloon by balloon; one already at hand (a page
    // translated before, a style change) shows at once.
    if (isShowing && widget.regions.isNotEmpty && !identical(widget.regions, oldWidget.regions)) {
      _reveal = TranslationReveal(_clock, now, moves: _moves);
      _revealUntil = now + math.min(0.6, (widget.regions.length - 1) * 0.06) + 0.45;
      _extend(_revealUntil);
    }
    final next = widget.progress;
    if (next != null) {
      if (_exit != null) _clear();
      _apply(next, animated: true);
    } else if (isShowing) {
      // The skeleton fades out (after the translation started coming in), then goes.
      _exit = now + (_reveal != null ? 0.15 : 0);
      _extend(_exit! + 0.3);
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  void _extend(double until) {
    _settle = math.max(_settle, until);
    if (!_clock.isAnimating) _clock.forward();
  }

  void _clear() {
    _glows.clear();
    _pieces.clear();
    _exit = null;
  }

  void _apply(ReaderTranslationProgress next, {required bool animated}) {
    if (next == _progress && _showing) return;
    _progress = next;
    final now = _now;
    final born = animated ? now : -10.0;
    final kept = next.glowing;
    final glowKeys = {for (final rect in kept) _key(rect): rect};
    for (final MapEntry(:key, value: glow) in _glows.entries) {
      if (!glowKeys.containsKey(key) && glow.died == null) glow.died = now;
    }
    for (final (order, rect) in kept.indexed) {
      final key = _key(rect);
      final glow = _glows[key];
      if (glow != null && glow.died == null) continue;
      // Blocks light up one after another in reading order, all within half a second.
      _glows[key] = _Glow(rect, born, order);
    }
    final pieceKeys = {for (final region in next.read) _key(region.placement ?? region.bounds)};
    for (final MapEntry(:key, value: piece) in _pieces.entries) {
      if (!pieceKeys.contains(key) && piece.died == null) piece.died = now;
    }
    for (final region in next.read) {
      final key = _key(region.placement ?? region.bounds);
      final piece = _pieces[key];
      if (piece != null && piece.died == null) continue;
      _pieces[key] = _Piece(region, born);
    }
    _extend(now + 1.0);
  }

  /// Once per frame while something moves: drops what finished fading, and stops the clock when nothing changes any more.
  void _tick() {
    final now = _now;
    var changed = false;
    if (_exit case final exit? when now >= exit + 0.3) {
      _clear();
      _progress = const ReaderTranslationProgress();
      // The skeleton's own fades went with it: only the translation's may still run.
      _settle = math.min(_settle, math.max(now, _revealUntil));
      changed = true;
    }
    if (_glows.values.any((glow) => glow.died != null && now >= glow.died! + 0.25)) {
      _glows.removeWhere((_, glow) => glow.died != null && now >= glow.died! + 0.25);
    }
    if (_pieces.values.any((piece) => piece.died != null && now >= piece.died! + 0.25)) {
      _pieces.removeWhere((_, piece) => piece.died != null && now >= piece.died! + 0.25);
      changed = true;
    }
    if (now >= _settle && !(_moves && _showing)) {
      _clock.stop();
      if (!_showing && _reveal != null) {
        _reveal = null;
        changed = true;
      }
    }
    if (changed && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style;
    final pieces = _pieces.values.toList();
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // The skeleton lies under the translation: its patches are the translation's own, so while it fades the new
          // text shows over the fading bars.
          if (_showing)
            ExcludeSemantics(
              child: RepaintBoundary(
                child: FadeTransition(
                  opacity: _clock.drive(_ClockValue((now) => _exit == null ? 1 : 1 - Curves.easeOut.transform(_through(now, _exit!, 0.3)))),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final size = constraints.biggest;
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          CustomPaint(painter: _SkeletonPainter(this, glows: true)),
                          // The block's lettering painted out at once, with the same patches the translation uses.
                          for (final piece in pieces)
                            for (final patch in piece.region.patches)
                              Positioned(
                                left: patch.area.left * size.width,
                                top: patch.area.top * size.height,
                                width: patch.area.width * size.width,
                                height: patch.area.height * size.height,
                                child: FadeTransition(
                                  opacity: _clock.drive(
                                    _ClockValue((now) {
                                      final shown = Curves.easeOut.transform(_through(now, piece.born, 0.28));
                                      final gone = piece.died == null ? 0.0 : _through(now, piece.died!, 0.25);
                                      return style.opacity * shown * (1 - gone);
                                    }),
                                  ),
                                  child: Image.memory(
                                    patch.png,
                                    fit: BoxFit.fill,
                                    gaplessPlayback: true,
                                    filterQuality: FilterQuality.medium,
                                    excludeFromSemantics: true,
                                  ),
                                ),
                              ),
                          CustomPaint(painter: _SkeletonPainter(this, glows: false)),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          if (widget.regions.isNotEmpty) TranslatedRegionsLayer(regions: widget.regions, style: style, reveal: _reveal),
        ],
      ),
    );
  }
}

/// The glows (under the patches) or the backings and bars (over them), repainted by the overlay's clock.
class _SkeletonPainter extends CustomPainter {
  _SkeletonPainter(this.state, {required this.glows}) : super(repaint: state._clock);
  final ReaderTranslationOverlayState state;
  final bool glows;

  static const glowColors = [Color(0xFFFF6B99), Color(0xFFA870FF), Color(0xFF4D9CFF), Color(0xFF40D1C9), Color(0xFFFFB547), Color(0xFFFF6B99)];
  static const tint = Color(0x1A9E73FF);

  /// Where a balloon sits in the wave that runs over the page: top first, then across in reading order.
  double _phase(Rect rect) {
    final across = state._progress.rightToLeft ? 1 - rect.center.dx : rect.center.dx;
    return rect.top * 0.9 + across * 0.35;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final now = state._now, moves = state._moves;
    if (glows) {
      for (final glow in state._glows.values) {
        _paintGlow(canvas, size, glow, now, moves);
      }
    } else {
      for (final piece in state._pieces.values) {
        _paintPiece(canvas, size, piece, now, moves);
      }
    }
  }

  void _paintGlow(Canvas canvas, Size size, _Glow glow, double now, bool moves) {
    final rect = glow.rect;
    final box = Rect.fromLTWH(rect.left * size.width, rect.top * size.height, rect.width * size.width, rect.height * size.height).inflate(4);
    final short = box.shortestSide;
    final radius = math.min(14.0, short * 0.28);
    final lineWidth = (short * 0.04).clamp(1.5, 2.5);
    final appearAt = glow.born + math.min(0.5, glow.order * 0.045);
    final appear = _through(now, appearAt, 0.5);
    final gone = glow.died == null ? 0.0 : _through(now, glow.died!, 0.25);
    final opacity = Curves.easeOut.transform(appear) * (1 - gone);
    if (opacity <= 0) return;
    final scale = 1.12 - 0.12 * _spring(math.max(0, now - appearAt));
    final phase = _phase(rect);
    canvas.save();
    canvas.translate(box.center.dx, box.center.dy);
    canvas.scale(scale);
    canvas.translate(-box.center.dx, -box.center.dy);
    if (opacity < 1) canvas.saveLayer(box.inflate(2), Paint()..color = Color.fromRGBO(0, 0, 0, opacity));
    // The tint breathes, 0.55 to 1 and back every 1.1 s.
    var breathe = 1.0;
    if (moves) {
      final cycle = ((now + phase) / 1.1) % 2;
      breathe = 0.55 + 0.45 * (cycle < 1 ? cycle : 2 - cycle);
    }
    final rounded = RRect.fromRectAndRadius(box, Radius.circular(radius));
    canvas.drawRRect(rounded, Paint()..color = tint.withValues(alpha: tint.a * breathe));
    // The outline in a turning gradient: one turn every 2.6 s, each block from its own angle.
    final angle = moves ? 2 * math.pi * (((now + phase * 2) / 2.6) % 1) : 0.0;
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = lineWidth
      ..shader = SweepGradient(colors: glowColors, transform: GradientRotation(angle - math.pi / 2)).createShader(box);
    canvas.drawRRect(RRect.fromRectAndRadius(box.deflate(lineWidth / 2), Radius.circular(radius)), ring);
    if (opacity < 1) canvas.restore();
    canvas.restore();
  }

  void _paintPiece(Canvas canvas, Size size, _Piece piece, double now, bool moves) {
    final lines = piece.lines(size);
    if (lines.isEmpty) return;
    final colors = piece.region.colors(state.widget.style);
    final gone = piece.died == null ? 0.0 : _through(now, piece.died!, 0.25);
    final area = lines.reduce((a, b) => a.expandToInclude(b));
    if (!piece.region.typeset) {
      // Nothing painted out: a backing like the translation's own covers the original while it waits.
      final shown = Curves.easeOut.transform(_through(now, piece.born, 0.28)) * (1 - gone);
      final backing = Rect.fromLTRB(area.left - 6, area.top - 5, area.right + 6, area.bottom + 5);
      canvas.drawRRect(
        RRect.fromRectAndRadius(backing, Radius.circular(math.min(10, backing.height / 2))),
        Paint()..color = colors.fill.withValues(alpha: colors.fill.a * shown),
      );
    }
    final opacity = Curves.easeOut.transform(_through(now, piece.born + 0.08, 0.3)) * (1 - gone);
    if (opacity <= 0) return;
    final path = Path();
    for (final line in lines) {
      path.addRRect(RRect.fromRectAndRadius(line, Radius.circular(line.height / 2)));
    }
    final text = colors.text;
    canvas.drawPath(path, Paint()..color = text.withValues(alpha: 0.16 * opacity));
    if (!moves) return;
    // A brighter band sweeps along the lines every 1.5 s, starting in reading order across the page.
    final cycle = ((now + _phase(piece.label)) % 1.5) / 1.5;
    final middle = -0.6 + 2.2 * cycle;
    double at(double fraction) => state._progress.rightToLeft ? area.right - fraction * area.width : area.left + fraction * area.width;
    final shine = Paint()
      ..shader = ui.Gradient.linear(
        Offset(at(middle - 0.4), area.center.dy),
        Offset(at(middle + 0.4), area.center.dy),
        [text.withValues(alpha: 0), text.withValues(alpha: 0.34 * opacity), text.withValues(alpha: 0)],
        const [0, 0.5, 1],
      );
    canvas.drawPath(path, shine);
  }

  @override
  bool shouldRepaint(_SkeletonPainter oldDelegate) => true;
}
