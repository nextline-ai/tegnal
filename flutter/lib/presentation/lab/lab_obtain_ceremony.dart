import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/lab/lab_app_icon.dart';
import '../../core/lab/lab_goods.dart';
import '../../core/lab/lab_shop.dart';
import '../../core/lab/lab_store.dart';
import '../../core/support/l10n.dart';
import 'lab_kit.dart';
import 'lab_shop_views.dart';
import '../design/announce.dart';

// The unboxing every shop good goes through when it is bought or downloaded. Ported from `LabObtainCeremony.swift`.

/// What the ceremony is for: buying an item, or bringing an owned item's files onto this device again (free).
enum LabObtainKind { purchase, download }

/// Why a purchase stopped before anything was fetched (a [LabBuyResult] other than bought).
class LabObtainError implements Exception {
  const LabObtainError(this.result);
  final LabBuyResult result;
  String get message => switch (result.kind) {
    'short' => L10n.text('lab.shop.shortButton', ['${result.short}']),
    'update' => L10n.text('lab.shop.update'),
    _ => L10n.text('lab.shop.failed'),
  };
}

/// Buys [item] through the ceremony: files first, 보석 last ([LabStore.obtain]). True once it was bought.
Future<bool> obtainWithCeremony(BuildContext context, LabShopItem item, {LabObtainKind kind = LabObtainKind.purchase}) async {
  Future<void> perform() async {
    if (kind == LabObtainKind.purchase) {
      final result = await LabStore.shared.obtain(item, LabGoods.shared.obtain);
      if (!result.isBought) throw LabObtainError(result);
    } else {
      await LabObtain.run(() => LabGoods.shared.obtain(item));
    }
  }

  final done = await Navigator.of(context, rootNavigator: true).push<bool>(
    PageRouteBuilder<bool>(
      opaque: true,
      fullscreenDialog: true,
      transitionDuration: const Duration(milliseconds: 350),
      reverseTransitionDuration: const Duration(milliseconds: 250),
      pageBuilder: (context, _, _) => LabObtainCeremony(item: item, kind: kind, perform: perform),
      transitionsBuilder: (context, animation, _, child) => FadeTransition(opacity: animation, child: child),
    ),
  );
  return done ?? false;
}

enum _Phase { working, opened, failed }

/// The full-screen unboxing (user, 2026-11-29): a gift box in the item's colour waits under the lab's dark vault light while
/// the work runs, for at least [LabObtain.minimum]; then the lid lifts, the item's art rises out of the box with the shop's
/// gem burst and sheen, and its name and where it is used follow. A failure shakes the box, says what went wrong and that no
/// 보석 were spent, and offers to try again. With reduced motion the box stays still, a plain progress indicator runs and the
/// art fades in. The route pops with true once the item was obtained.
class LabObtainCeremony extends StatefulWidget {
  const LabObtainCeremony({super.key, required this.item, required this.kind, required this.perform});
  final LabShopItem item;
  final LabObtainKind kind;
  final Future<void> Function() perform;

  @override
  State<LabObtainCeremony> createState() => _LabObtainCeremonyState();
}

class _LabObtainCeremonyState extends State<LabObtainCeremony> with TickerProviderStateMixin {
  var _phase = _Phase.working;
  String _failure = '';
  int _line = 0;
  Timer? _ticker;
  late final _bob = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));
  late final _orbit = AnimationController(vsync: this, duration: const Duration(seconds: 6));
  late final _open = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  late final _burst = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  late final _sheen = AnimationController(vsync: this, duration: const Duration(milliseconds: 1000));
  late final _shake = AnimationController(vsync: this, duration: const Duration(milliseconds: 500));
  late final _rays = AnimationController(vsync: this, duration: const Duration(seconds: 24));
  bool _reduce = false;

  LabShopItem get item => widget.item;
  Color get _color => LabShopStyle.color(item);

  List<String> get _lines => [
    for (final key
        in widget.kind == LabObtainKind.purchase
            ? ['lab.obtain.wrapping', item.downloads ? 'lab.obtain.fetching' : 'lab.obtain.checking', 'lab.obtain.almost']
            : ['lab.obtain.fetching', 'lab.obtain.checking', 'lab.obtain.almost'])
      L10n.text(key),
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final first = !_started;
    _reduce = MediaQuery.disableAnimationsOf(context);
    if (first) {
      _started = true;
      _run();
    }
  }

  bool _started = false;

  @override
  void dispose() {
    _ticker?.cancel();
    for (final controller in [_bob, _orbit, _open, _burst, _sheen, _shake, _rays]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _run() async {
    setState(() {
      _phase = _Phase.working;
      _line = 0;
    });
    _open.value = 0;
    if (!_reduce) {
      _bob.repeat(reverse: true);
      _orbit.repeat();
    }
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 1100), (timer) {
      if (!mounted || _line >= _lines.length - 1) return timer.cancel();
      setState(() => _line += 1);
    });
    try {
      await widget.perform();
      if (!mounted) return;
      _ticker?.cancel();
      _bob.stop();
      _orbit.stop();
      setState(() => _phase = _Phase.opened);
      LabHaptic.pass();
      announce(context, '${L10n.text(widget.kind == LabObtainKind.purchase ? 'lab.obtain.bought' : 'lab.obtain.received')} ${widget.item.name.text}');
      if (_reduce) {
        _open.value = 1;
      } else {
        _rays.repeat();
        await _open.forward(from: 0);
        _burst.forward(from: 0);
        _sheen.forward(from: 0);
      }
    } on Object catch (error) {
      if (!mounted) return;
      _ticker?.cancel();
      _bob.stop();
      _orbit.stop();
      LabHaptic.miss();
      setState(() {
        _phase = _Phase.failed;
        _failure = error is LabObtainError ? error.message : LabGoods.message(error);
      });
      announce(context, '${L10n.text('lab.obtain.failed')} $_failure');
      if (!_reduce) _shake.forward(from: 0);
    }
  }

  @override
  Widget build(BuildContext context) => CupertinoTheme(
    data: const CupertinoThemeData(brightness: Brightness.dark),
    child: PopScope(
      canPop: _phase != _Phase.working,
      child: ColoredBox(
        key: const Key('lab.obtain'),
        color: const Color(0xFF0E0E10),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _background(),
            SafeArea(
              child: Column(
                children: [
                  const Spacer(),
                  SizedBox(height: 300, child: _stage()),
                  Padding(padding: const EdgeInsets.fromLTRB(28, 28, 28, 0), child: _caption()),
                  const Spacer(),
                  Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 12), child: _buttons()),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  /// The shop wallet's dark vault, lit from above in the item's colour.
  Widget _background() => Stack(
    fit: StackFit.expand,
    children: [
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF2A2118), Color(0xFF0E0E10)]),
        ),
      ),
      AnimatedContainer(
        duration: const Duration(milliseconds: 800),
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -0.28),
            radius: 0.9,
            colors: [
              _color.withValues(alpha: _phase == _Phase.opened ? 0.55 : 0.35),
              _color.withValues(alpha: 0),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _stage() {
    final art = AnimatedBuilder(
      animation: Listenable.merge([_open, _sheen]),
      builder: (context, _) {
        final t = _reduce ? 1.0 : Curves.easeOutBack.transform(((_open.value - 0.35) / 0.65).clamp(0.0, 1.0));
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, 70 * (1 - t)),
            child: Transform.scale(
              scale: 0.45 + 0.55 * t,
              child: Container(
                width: 230,
                height: 170,
                decoration: ShapeDecoration(
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(26),
                    side: const BorderSide(color: Color(0x2EFFFFFF)),
                  ),
                  shadows: [BoxShadow(color: _color.withValues(alpha: 0.55), blurRadius: 26, offset: const Offset(0, 12))],
                ),
                child: ClipRSuperellipse(
                  borderRadius: BorderRadius.circular(26),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      LabShopArt(item: item, symbolSize: 58),
                      LabSheen(progress: _sheen.value),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    return ExcludeSemantics(
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          if (_phase == _Phase.opened && !_reduce)
            AnimatedBuilder(
              animation: Listenable.merge([_rays, _open]),
              builder: (context, _) => Opacity(
                opacity: (_open.value * 1.4).clamp(0.0, 0.9),
                child: Transform.rotate(
                  angle: _rays.value * 2 * math.pi,
                  child: CustomPaint(size: const Size(520, 520), painter: _RaysPainter(_color)),
                ),
              ),
            ),
          if (_phase == _Phase.opened) art,
          if (_phase == _Phase.opened && !_reduce)
            SizedBox(
              width: 300,
              height: 300,
              child: LabShopBurst(animation: _burst, color: _color, seal: false),
            ),
          if (_phase != _Phase.opened || (!_reduce && _open.value < 1))
            AnimatedBuilder(
              animation: Listenable.merge([_bob, _open, _shake]),
              builder: (context, _) {
                final working = _phase == _Phase.working && !_reduce;
                final bob = working ? Curves.easeInOut.transform(_bob.value) : 0.5;
                final shake = _shake.isAnimating ? math.sin(_shake.value * math.pi * 6) * 10 : 0.0;
                final fade = _phase == _Phase.opened ? (1 - ((_open.value - 0.5) / 0.4).clamp(0.0, 1.0)) : 1.0;
                return Opacity(
                  opacity: fade,
                  child: Transform.translate(
                    offset: Offset(shake, working ? -8 * bob : 0),
                    child: Transform.rotate(
                      angle: working ? (bob - 0.5) * 3 * math.pi / 180 : 0,
                      child: SizedBox(
                        width: 170,
                        height: 170,
                        child: CustomPaint(
                          painter: LabGiftBoxPainter(
                            hex: LabShopStyle.hex(item),
                            lid: _phase == _Phase.opened ? Curves.easeOut.transform((_open.value / 0.6).clamp(0.0, 1.0)) : 0,
                            dimmed: _phase == _Phase.failed,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          if (_phase == _Phase.working && !_reduce)
            AnimatedBuilder(
              animation: _orbit,
              builder: (context, _) => CustomPaint(size: const Size(280, 280), painter: _OrbitPainter(_orbit.value * 360)),
            ),
        ],
      ),
    );
  }

  Widget _caption() {
    final white = const Color(0xFFFFFFFF);
    switch (_phase) {
      case _Phase.working:
        return Semantics(
          liveRegion: true,
          child: Column(
            children: [
              Text(
                item.name.text,
                textAlign: TextAlign.center,
                style: LabFont.text(15, weight: FontWeight.w600, color: const Color(0x99FFFFFF)),
              ),
              const SizedBox(height: 10),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 350),
                child: Text(
                  _lines[math.min(_line, _lines.length - 1)],
                  key: ValueKey(_line),
                  textAlign: TextAlign.center,
                  style: LabFont.text(22, weight: FontWeight.w700, color: white),
                ),
              ),
              const SizedBox(height: 16),
              if (_reduce) const CupertinoActivityIndicator(color: Color(0xFFFFFFFF)) else const SizedBox(width: 140, height: 4, child: _RunningBar()),
            ],
          ),
        );
      case _Phase.opened:
        return AnimatedBuilder(
          animation: _open,
          builder: (context, child) => Opacity(opacity: _reduce ? 1 : ((_open.value - 0.5) / 0.5).clamp(0.0, 1.0), child: child),
          child: Semantics(
            liveRegion: true,
            child: Column(
              key: const Key('lab.obtain.done'),
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(CupertinoIcons.checkmark_seal_fill, size: 17, color: LabPalette.pass.darkColor),
                    const SizedBox(width: 6),
                    Text(
                      L10n.text(widget.kind == LabObtainKind.purchase ? 'lab.obtain.bought' : 'lab.obtain.received'),
                      style: LabFont.text(14, weight: FontWeight.w800, color: LabPalette.pass.darkColor),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  item.name.text,
                  textAlign: TextAlign.center,
                  style: LabFont.text(30, weight: FontWeight.w700, color: white),
                ),
                if (item.goodsScope case final scope?) ...[const SizedBox(height: 10), LabScopeChip(scope: scope, onDark: true)],
              ],
            ),
          ),
        );
      case _Phase.failed:
        return Semantics(
          liveRegion: true,
          child: Column(
            children: [
              Text(
                L10n.text('lab.obtain.failed'),
                textAlign: TextAlign.center,
                style: LabFont.text(22, weight: FontWeight.w700, color: white),
              ),
              const SizedBox(height: 10),
              Text(
                _failure,
                textAlign: TextAlign.center,
                style: LabFont.text(15, color: const Color(0xB3FFFFFF)),
              ),
              if (widget.kind == LabObtainKind.purchase) ...[
                const SizedBox(height: 10),
                Row(
                  key: const Key('lab.obtain.notCharged'),
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(CupertinoIcons.suit_diamond, size: 14, color: Color(0xFFFFD36B)),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        L10n.text('lab.obtain.notCharged'),
                        style: LabFont.text(13, weight: FontWeight.w600, color: const Color(0xFFFFD36B)),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
    }
  }

  Widget _buttons() {
    Widget wide(String title, Key key, VoidCallback onPressed, {bool prominent = true}) => LabButton(
      key: key,
      expand: true,
      radius: null,
      style: prominent ? LabButtonStyle.primary : LabButtonStyle.secondary,
      onPressed: onPressed,
      child: Text(
        title,
        style: LabFont.text(17, weight: FontWeight.w700, color: prominent ? const Color(0xFF000000) : const Color(0xFFFFFFFF)),
      ),
    );
    switch (_phase) {
      case _Phase.working:
        // Nothing to press while the box is being opened; the space is kept so nothing jumps.
        return const SizedBox(height: 52);
      case _Phase.opened:
        return AnimatedBuilder(
          animation: _open,
          builder: (context, child) => _reduce || _open.value >= 1 ? child! : const SizedBox(height: 52),
          child: wide(L10n.text('lab.season.continue'), const Key('lab.obtain.continue'), () => Navigator.of(context).pop(true)),
        );
      case _Phase.failed:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            wide(L10n.text('Try Again'), const Key('lab.obtain.retry'), _run),
            const SizedBox(height: 10),
            wide(L10n.text('Close'), const Key('lab.obtain.close'), () => Navigator.of(context).pop(false), prominent: false),
          ],
        );
    }
  }
}

/// A gift box in an item's colour, tied with a gold ribbon: a body, a lid that lifts off ([lid] 0 to 1), and a bow.
class LabGiftBoxPainter extends CustomPainter {
  const LabGiftBoxPainter({required this.hex, this.lid = 0, this.dimmed = false});
  final String hex;
  final double lid;
  final bool dimmed;

  Color _tone(double amount) {
    final color = LabShopStyle.shade(hex, amount);
    if (!dimmed) return color;
    final grey = (0.3 * color.r + 0.59 * color.g + 0.11 * color.b) * 255;
    return Color.fromARGB(255, grey.round(), grey.round(), grey.round());
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final gold = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFFFE29A), Color(0xFFE0A21C)],
      ).createShader(Offset.zero & size);
    if (lid > 0) {
      canvas.drawOval(
        Rect.fromCenter(center: Offset(w / 2, h * 0.42), width: w * 0.95, height: h * 0.5),
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFFFFE7A8).withValues(alpha: 0.9 * lid),
              const Color(0x00FFE7A8),
            ],
          ).createShader(Rect.fromCenter(center: Offset(w / 2, h * 0.42), width: w * 0.95, height: h * 0.5)),
      );
    }
    // The body.
    final body = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(w / 2, h * 0.68), width: w * 0.78, height: h * 0.56), Radius.circular(w * 0.08));
    canvas.save();
    canvas.clipRRect(body);
    canvas.drawRRect(
      body,
      Paint()..shader = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [_tone(0.12), _tone(-0.35)]).createShader(body.outerRect),
    );
    canvas.drawRect(Rect.fromCenter(center: body.center, width: w * 0.14, height: body.height), gold);
    canvas.restore();
    canvas.drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x24FFFFFF),
    );
    // The lid with its band and bow, lifting away when opened.
    canvas.save();
    final lidCenter = Offset(w / 2 + w * 0.18 * lid, h * 0.36 - h * 0.7 * lid);
    canvas.translate(lidCenter.dx, lidCenter.dy);
    canvas.rotate(24 * math.pi / 180 * lid);
    final layer = Paint()..color = Color.fromRGBO(0, 0, 0, 1 - lid);
    canvas.saveLayer(Rect.fromCenter(center: Offset.zero, width: w * 1.2, height: h * 0.8), layer);
    final top = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: w * 0.88, height: h * 0.18), Radius.circular(w * 0.06));
    canvas.drawRRect(
      top.shift(const Offset(0, 4)),
      Paint()
        ..color = const Color(0x4D000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.save();
    canvas.clipRRect(top);
    canvas.drawRRect(
      top,
      Paint()..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_tone(0.25), _tone(-0.1)]).createShader(top.outerRect),
    );
    canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: w * 0.14, height: top.height), gold);
    canvas.restore();
    // The bow: two loops and their knot.
    final bow = Rect.fromCenter(center: Offset(0, -h * 0.15), width: w * 0.42, height: h * 0.2);
    final knot = Offset(bow.center.dx, bow.top + bow.height * 0.82);
    final path = Path()
      ..moveTo(knot.dx, knot.dy)
      ..cubicTo(bow.left - bow.width * 0.05, bow.top, bow.left, bow.top + bow.height * 1.05, knot.dx, knot.dy)
      ..moveTo(knot.dx, knot.dy)
      ..cubicTo(bow.right + bow.width * 0.05, bow.top, bow.right, bow.top + bow.height * 1.05, knot.dx, knot.dy)
      ..addOval(Rect.fromCenter(center: knot, width: bow.width * 0.18, height: bow.height * 0.32));
    canvas.drawPath(path, gold);
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(LabGiftBoxPainter old) => old.hex != hex || old.lid != lid || old.dimmed != dimmed;
}

/// Small gems circling the box while it waits.
class _OrbitPainter extends CustomPainter {
  const _OrbitPainter(this.angle);
  final double angle;

  @override
  void paint(Canvas canvas, Size size) {
    final r = math.min(size.width, size.height) / 2;
    for (var index = 0; index < 6; index++) {
      final a = (angle + index * 60) * math.pi / 180;
      final center = Offset(r + math.cos(a) * r * 0.92, r + math.sin(a) * r * 0.42 + 20);
      final side = index.isEven ? 11.0 : 8.0;
      final alpha = 0.35 + 0.65 * (math.sin(a) + 1) / 2;
      final color = (index % 3 == 0 ? const Color(0xFFFFD36B) : const Color(0xBFFFFFFF)).withValues(alpha: alpha);
      final diamond = Path()
        ..moveTo(center.dx, center.dy - side / 2)
        ..lineTo(center.dx + side / 2, center.dy)
        ..lineTo(center.dx, center.dy + side / 2)
        ..lineTo(center.dx - side / 2, center.dy)
        ..close();
      canvas.drawPath(diamond, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_OrbitPainter old) => old.angle != angle;
}

/// Soft rays turning behind what came out of the box.
class _RaysPainter extends CustomPainter {
  const _RaysPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final rect = Rect.fromCircle(center: center, radius: size.width / 2);
    final colors = [
      for (var i = 0; i < 4; i++) ...[color.withValues(alpha: 0.35), const Color(0x00FFFFFF), const Color(0x1FFFFFFF), const Color(0x00FFFFFF)],
      color.withValues(alpha: 0.35),
    ];
    final sweep = Paint()..shader = SweepGradient(colors: colors).createShader(rect);
    canvas.saveLayer(rect, Paint());
    canvas.drawCircle(center, size.width / 2, sweep);
    canvas.drawCircle(
      center,
      size.width / 2,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = const RadialGradient(colors: [Color(0xFFFFFFFF), Color(0x00FFFFFF)], stops: [0.1, 1]).createShader(rect),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RaysPainter old) => old.color != color;
}

/// A thin bar with a light running along it: something is happening, with no promise of how long.
class _RunningBar extends StatefulWidget {
  const _RunningBar();
  @override
  State<_RunningBar> createState() => _RunningBarState();
}

class _RunningBarState extends State<_RunningBar> with SingleTickerProviderStateMixin {
  late final _run = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  /// With animations off the light rests in the middle of the bar.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _run
        ..stop()
        ..value = 0.5;
    } else if (!_run.isAnimating) {
      _run.repeat();
    }
  }

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(2),
    child: LayoutBuilder(
      builder: (context, constraints) => AnimatedBuilder(
        animation: _run,
        builder: (context, _) {
          final width = constraints.maxWidth;
          final x = -width * 0.45 + (width * 1.45) * Curves.easeInOut.transform(_run.value);
          return Stack(
            children: [
              const Positioned.fill(child: ColoredBox(color: Color(0x24FFFFFF))),
              Positioned(
                left: x,
                top: 0,
                bottom: 0,
                width: width * 0.45,
                child: const DecoratedBox(
                  decoration: BoxDecoration(gradient: LinearGradient(colors: [Color(0x00FFD36B), Color(0xFFFFD36B), Color(0x00FFD36B)])),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// The icon a scope draws.
IconData labScopeIcon(LabGoodsScope scope) => switch (scope) {
  LabGoodsScope.images => CupertinoIcons.photo_on_rectangle,
  LabGoodsScope.comics => CupertinoIcons.book,
  LabGoodsScope.video => CupertinoIcons.play_rectangle,
  LabGoodsScope.viewing => CupertinoIcons.rectangle_on_rectangle,
  LabGoodsScope.learning => CupertinoIcons.book_solid,
  LabGoodsScope.app => CupertinoIcons.device_phone_portrait,
};

/// Where a good or add-on is used, as a small chip: "Image Mode".
class LabScopeChip extends StatelessWidget {
  const LabScopeChip({super.key, required this.scope, this.onDark = false, this.compact = false});
  final LabGoodsScope scope;
  final bool onDark;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final color = onDark ? const Color(0xFFFFFFFF) : labSecondary(context);
    return Semantics(
      label: scope.note,
      excludeSemantics: true,
      child: Container(
        key: Key('lab.scope.${scope.name}'),
        padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 10, vertical: compact ? 4 : 6),
        decoration: ShapeDecoration(color: onDark ? const Color(0x61000000) : LabPalette.surface(context, 1), shape: const StadiumBorder()),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(labScopeIcon(scope), size: compact ? 11 : 13, color: color),
            SizedBox(width: compact ? 4 : 5),
            Text(
              scope.title,
              maxLines: 1,
              style: LabFont.text(compact ? 10 : 12, weight: FontWeight.w700, color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// The TEGNAL symbol of the app icon (TEG over NAL), from `AppIcon.icon/Assets/symbol.svg` in its 1024-point square.
class TegnalMarkPainter extends CustomPainter {
  const TegnalMarkPainter(this.color);
  final Color color;

  static final Path _mark = Path()
    ..moveTo(224.27, 291.11)
    ..lineTo(394.04, 291.11)
    ..lineTo(395.65, 342.13)
    ..lineTo(388.47, 342.13)
    ..cubicTo(384.95, 326.1, 380.48, 315.67, 375.06, 310.83)
    ..cubicTo(369.64, 305.99, 358.22, 303.57, 340.83, 303.57)
    ..lineTo(324.12, 303.57)
    ..lineTo(324.12, 457.21)
    ..cubicTo(324.12, 468.78, 325.93, 475.95, 329.54, 478.72)
    ..cubicTo(333.16, 481.49, 341.07, 483.31, 353.29, 484.19)
    ..lineTo(353.29, 489.76)
    ..lineTo(265.77, 489.76)
    ..lineTo(265.77, 484.19)
    ..cubicTo(278.47, 483.22, 286.39, 481.13, 289.52, 477.92)
    ..cubicTo(292.65, 474.71, 294.21, 466.64, 294.21, 453.7)
    ..lineTo(294.21, 303.58)
    ..lineTo(277.35, 303.58)
    ..cubicTo(260.73, 303.58, 249.42, 305.98, 243.41, 310.76)
    ..cubicTo(237.4, 315.55, 232.88, 326.01, 229.85, 342.13)
    ..lineTo(222.52, 342.13)
    ..lineTo(224.28, 291.11)
    ..close()
    ..moveTo(405.18, 484.19)
    ..cubicTo(416.22, 483.02, 423.38, 481.06, 426.66, 478.28)
    ..cubicTo(429.93, 475.51, 431.57, 468.49, 431.57, 457.21)
    ..lineTo(431.57, 323.65)
    ..cubicTo(431.57, 313, 429.96, 306.03, 426.73, 302.76)
    ..cubicTo(423.51, 299.49, 416.32, 297.46, 405.18, 296.68)
    ..lineTo(405.18, 291.11)
    ..lineTo(564.69, 291.11)
    ..lineTo(565.72, 334.07)
    ..lineTo(558.1, 334.07)
    ..cubicTo(555.56, 320.84, 551.75, 312.28, 546.67, 308.39)
    ..cubicTo(541.59, 304.5, 530.25, 302.55, 512.66, 302.55)
    ..lineTo(471.78, 302.55)
    ..cubicTo(467.37, 302.55, 464.65, 303.26, 463.62, 304.68)
    ..cubicTo(462.59, 306.1, 462.08, 308.76, 462.08, 312.67)
    ..lineTo(462.08, 379.67)
    ..lineTo(508.41, 379.67)
    ..cubicTo(521.21, 379.67, 529.37, 377.78, 532.89, 373.98)
    ..cubicTo(536.41, 370.18, 539.24, 362.51, 541.39, 350.93)
    ..lineTo(548.43, 350.93)
    ..lineTo(548.43, 420.27)
    ..lineTo(541.39, 420.27)
    ..cubicTo(539.14, 408.64, 536.26, 400.94, 532.74, 397.18)
    ..cubicTo(529.22, 393.42, 521.11, 391.54, 508.4, 391.54)
    ..lineTo(462.07, 391.54)
    ..lineTo(462.07, 465.87)
    ..cubicTo(462.07, 471.83, 463.95, 475.35, 467.72, 476.43)
    ..cubicTo(471.49, 477.51, 482.77, 478.04, 501.57, 478.04)
    ..cubicTo(521.93, 478.04, 536.95, 475.82, 546.64, 471.37)
    ..cubicTo(556.33, 466.92, 565.04, 456.15, 572.76, 439.04)
    ..lineTo(581.12, 439.04)
    ..lineTo(567.49, 489.77)
    ..lineTo(405.2, 489.77)
    ..lineTo(405.2, 484.2)
    ..close()
    ..moveTo(730.65, 292.43)
    ..cubicTo(741.89, 295.66, 748.34, 297.27, 750, 297.27)
    ..cubicTo(754.3, 297.27, 757.35, 296.44, 759.16, 294.78)
    ..cubicTo(760.97, 293.12, 762.51, 290.73, 763.78, 287.6)
    ..lineTo(770.38, 287.6)
    ..lineTo(772.73, 350.79)
    ..lineTo(765.84, 350.79)
    ..cubicTo(759.68, 336.23, 753.33, 325.38, 746.78, 318.24)
    ..cubicTo(734.95, 305.73, 719.56, 299.47, 700.6, 299.47)
    ..cubicTo(681.64, 299.47, 664.41, 306.78, 649.8, 321.39)
    ..cubicTo(635.19, 336, 627.88, 360.07, 627.88, 393.59)
    ..cubicTo(627.88, 421.25, 635.16, 442.85, 649.72, 458.39)
    ..cubicTo(664.28, 473.93, 682.27, 481.7, 703.67, 481.7)
    ..cubicTo(707.29, 481.7, 711.54, 481.36, 716.43, 480.68)
    ..cubicTo(721.32, 480, 725.96, 478.93, 730.36, 477.46)
    ..cubicTo(737.49, 475.12, 741.94, 473.1, 743.7, 471.39)
    ..cubicTo(745.46, 469.68, 746.34, 467.17, 746.34, 463.85)
    ..lineTo(746.34, 416.02)
    ..cubicTo(746.34, 404.42, 744.7, 397.2, 741.43, 394.35)
    ..cubicTo(738.15, 391.5, 731, 389.73, 719.95, 389.04)
    ..lineTo(719.95, 383.47)
    ..lineTo(796.48, 383.47)
    ..lineTo(796.48, 389.04)
    ..cubicTo(789.05, 389.53, 784.11, 390.75, 781.67, 392.71)
    ..cubicTo(777.57, 395.84, 775.51, 402.29, 775.51, 412.06)
    ..lineTo(775.51, 471.14)
    ..cubicTo(775.51, 474.66, 766.88, 479.35, 749.64, 485.21)
    ..cubicTo(732.39, 491.07, 715.8, 494.01, 699.87, 494.01)
    ..cubicTo(670.55, 494.01, 645.82, 485.46, 625.69, 468.35)
    ..cubicTo(603.5, 449.49, 592.41, 424.17, 592.41, 392.41)
    ..cubicTo(592.41, 364.46, 601.26, 340.51, 618.95, 320.57)
    ..cubicTo(638.4, 298.58, 664.2, 287.58, 696.36, 287.58)
    ..cubicTo(707.99, 287.58, 719.43, 289.19, 730.67, 292.42)
    ..close()
    ..moveTo(231.08, 727.59)
    ..cubicTo(243.12, 726.36, 250.85, 723.64, 254.27, 719.42)
    ..cubicTo(257.68, 715.2, 259.39, 705.42, 259.39, 690.07)
    ..lineTo(259.39, 561.72)
    ..lineTo(255.41, 557.03)
    ..cubicTo(251.14, 552.01, 247.52, 548.91, 244.53, 547.72)
    ..cubicTo(241.54, 546.53, 237.06, 545.85, 231.09, 545.66)
    ..lineTo(231.09, 540.25)
    ..lineTo(280.8, 540.25)
    ..lineTo(393.25, 679.63)
    ..lineTo(393.25, 582.82)
    ..cubicTo(393.25, 566.9, 390.88, 556.53, 386.14, 551.73)
    ..cubicTo(383.01, 548.62, 376.09, 546.6, 365.37, 545.65)
    ..lineTo(365.37, 540.24)
    ..lineTo(433.79, 540.24)
    ..lineTo(433.79, 545.65)
    ..cubicTo(422.7, 546.79, 415.3, 549.49, 411.6, 553.76)
    ..cubicTo(407.9, 558.03, 406.05, 567.8, 406.05, 583.06)
    ..lineTo(406.05, 736.4)
    ..lineTo(401.07, 736.4)
    ..lineTo(272.19, 576.66)
    ..lineTo(272.19, 690.07)
    ..cubicTo(272.19, 705.99, 274.51, 716.36, 279.16, 721.19)
    ..cubicTo(282.19, 724.32, 288.98, 726.45, 299.5, 727.58)
    ..lineTo(299.5, 732.99)
    ..lineTo(231.08, 732.99)
    ..lineTo(231.08, 727.58)
    ..close()
    ..moveTo(418.49, 735.99)
    ..lineTo(418.49, 730.58)
    ..cubicTo(425.98, 729.74, 431.6, 726.92, 435.35, 722.12)
    ..cubicTo(439.1, 717.33, 445.52, 704.22, 454.61, 682.79)
    ..lineTo(515.3, 539.83)
    ..lineTo(521.1, 539.83)
    ..lineTo(593.68, 704.98)
    ..cubicTo(598.52, 715.92, 602.38, 722.69, 605.27, 725.28)
    ..cubicTo(608.16, 727.87, 613.02, 729.64, 619.85, 730.58)
    ..lineTo(619.85, 735.99)
    ..lineTo(545.77, 735.99)
    ..lineTo(545.77, 730.58)
    ..cubicTo(554.28, 729.82, 559.77, 728.9, 562.23, 727.82)
    ..cubicTo(564.69, 726.74, 565.93, 724.07, 565.93, 719.82)
    ..cubicTo(565.93, 718.41, 565.45, 715.91, 564.51, 712.32)
    ..cubicTo(563.56, 708.73, 562.23, 704.96, 560.53, 700.99)
    ..lineTo(548.87, 672.97)
    ..lineTo(472.1, 672.97)
    ..cubicTo(464.53, 692.03, 460.02, 703.66, 458.55, 707.86)
    ..cubicTo(457.08, 712.06, 456.34, 715.39, 456.34, 717.84)
    ..cubicTo(456.34, 722.75, 458.33, 726.15, 462.31, 728.03)
    ..cubicTo(464.77, 729.16, 469.41, 730.01, 476.22, 730.58)
    ..lineTo(476.22, 735.99)
    ..lineTo(418.49, 735.99)
    ..close()
    ..moveTo(543.95, 661.17)
    ..lineTo(510.57, 580.94)
    ..lineTo(477.03, 661.17)
    ..lineTo(543.95, 661.17)
    ..close()
    ..moveTo(627.85, 730.5)
    ..cubicTo(638.73, 729.35, 645.79, 727.41, 649.01, 724.68)
    ..cubicTo(652.24, 721.95, 653.85, 715.03, 653.85, 703.92)
    ..lineTo(653.85, 572.32)
    ..cubicTo(653.85, 561.82, 652.26, 554.96, 649.08, 551.73)
    ..cubicTo(645.9, 548.5, 638.82, 546.51, 627.84, 545.73)
    ..lineTo(627.84, 540.24)
    ..lineTo(711.34, 540.24)
    ..lineTo(711.34, 545.73)
    ..cubicTo(700.46, 546.31, 693.16, 548.09, 689.45, 551.08)
    ..cubicTo(685.74, 554.07, 683.89, 560.47, 683.89, 570.29)
    ..lineTo(683.89, 712.44)
    ..cubicTo(683.89, 715.72, 684.44, 718.29, 685.55, 720.17)
    ..cubicTo(686.66, 722.05, 689.09, 723.23, 692.85, 723.71)
    ..cubicTo(695.07, 724, 697.41, 724.19, 699.87, 724.29)
    ..cubicTo(702.33, 724.39, 706.93, 724.43, 713.68, 724.43)
    ..cubicTo(740, 724.43, 757.79, 722.26, 767.05, 717.93)
    ..cubicTo(776.31, 713.6, 785.27, 702.52, 793.95, 684.7)
    ..lineTo(801.47, 684.7)
    ..lineTo(787.01, 735.98)
    ..lineTo(627.83, 735.98)
    ..lineTo(627.83, 730.49)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(size.width, size.height) / 1024;
    canvas.save();
    canvas.translate(size.width / 2 - 512 * scale, size.height / 2 - 512 * scale);
    canvas.scale(scale);
    canvas.drawPath(_mark, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(TegnalMarkPainter old) => old.color != color;
}

/// An app icon as the launcher shows it: its fill and the symbol, in a rounded square.
class LabAppIconPreview extends StatelessWidget {
  const LabAppIconPreview({super.key, required this.icon, this.size = 64});
  final LabAppIcon? icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = icon?.colors ?? (top: 0xFFECEEEE, bottom: 0xFFFFFFFF, ink: 0xFF000000);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: ShapeDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(colors.top), Color(colors.bottom)]),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(size * 0.225),
            side: const BorderSide(color: Color(0x29FFFFFF), width: 0.75),
          ),
          shadows: [BoxShadow(color: const Color(0x59000000), blurRadius: size * 0.18, offset: Offset(0, size * 0.06))],
        ),
        child: CustomPaint(painter: TegnalMarkPainter(Color(colors.ink))),
      ),
    );
  }
}
