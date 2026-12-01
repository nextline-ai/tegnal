import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/support/l10n.dart';
import '../../core/support/network_bypass.dart';
import '../design/tegnal_theme.dart';

/// `SiteCooldownNotice`: shown while a website is pausing picture downloads because they came too
/// fast: what is going on, when it ends on its own, and a way to try again now (which also sends the
/// website back to its usual route, the fix that used to need Bypass Network Filtering turned off).
class SiteCooldownNotice extends StatefulWidget {
  const SiteCooldownNotice({super.key, this.cooldown});

  /// Tests pass their own; the app shows [SiteCooldown.shared].
  final SiteCooldown? cooldown;

  @override
  State<SiteCooldownNotice> createState() => _SiteCooldownNoticeState();
}

class _SiteCooldownNoticeState extends State<SiteCooldownNotice> {
  SiteCooldown get _cooldown => widget.cooldown ?? SiteCooldown.shared;
  List<({String site, DateTime until})> _refusing = const [];
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _cooldown.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    _cooldown.removeListener(_changed);
    _tick?.cancel();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() => _refusing = _cooldown.refusing);
    // The seconds count down while a pause shows.
    if (_refusing.isEmpty) {
      _tick?.cancel();
      _tick = null;
    } else {
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) => _changed());
    }
  }

  @override
  Widget build(BuildContext context) {
    final first = _refusing.firstOrNull;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween(begin: const Offset(0, 0.3), end: Offset.zero).animate(animation),
          child: child,
        ),
      ),
      child: first == null ? const SizedBox.shrink() : _notice(context, first.site, first.until),
    );
  }

  Widget _notice(BuildContext context, String site, DateTime until) {
    final remaining = until.difference(DateTime.now());
    final seconds = remaining.isNegative ? 0 : (remaining.inMilliseconds / 1000).ceil();
    return Padding(
      key: ValueKey(site),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: TegnalColors.secondaryBackground.resolveFrom(context),
          shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(18)),
          shadows: const [BoxShadow(color: Color(0x26000000), blurRadius: 16, offset: Offset(0, 4))],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(CupertinoIcons.hourglass, size: 20, color: CupertinoColors.systemOrange.resolveFrom(context)),
              const SizedBox(width: 12),
              Expanded(
                child: MergeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        L10n.text('network.cooldown.title', [site]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        L10n.text('network.cooldown.detail', ['$seconds']),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TegnalType.style(12, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Semantics(
                identifier: 'network.cooldown.retry',
                child: CupertinoButton.filled(
                  sizeStyle: CupertinoButtonSize.small,
                  onPressed: () => _cooldown.clear(site),
                  child: Text(L10n.text('network.cooldown.retry')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
