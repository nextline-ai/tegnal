import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/chat/chat_models.dart' show ChatCredits;
import '../../core/support/l10n.dart';
import '../chat/chat_rich_text.dart' show ChatInlineText;
import '../chat/chat_views.dart' show ChatFormat;
import '../content/image_translation.dart' show AITranslationModel;
import '../design/alert_dialog.dart' show TegnalAlertDialog;
import '../design/grouped_form.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import 'settings_assistant.dart';
import 'settings_home.dart';
import 'settings_on_device.dart' show SettingsOnDeviceOnly;
import 'settings_rows.dart';

/// `SettingsAssistantHero`: the Settings Assistant at the top of Settings. A large card with a glow in system colors,
/// suggestions to start, the latest requests with what changed and Undo, and a field to ask in. ⓘ at its corner tells
/// where answers come from and the credits left, and holds Use On-Device AI Only where Gemini Nano runs.
class SettingsAssistantCard extends StatefulWidget {
  const SettingsAssistantCard({
    super.key,
    required this.assistant,
    required this.suggestions,
    required this.minHeight,
    required this.ask,
    required this.undo,
    required this.open,
    this.credits,
    this.onDevice,
    this.onDeviceStatus,
    this.onDeviceDownload,
  });
  final SettingsAssistant assistant;

  /// The on-device engine's name when this device may have one ("Gemini Nano"); ⓘ asks [onDeviceStatus] whether it is
  /// ready before it shows Use On-Device AI Only.
  final String? onDevice;
  final Future<String> Function()? onDeviceStatus;

  /// Starts the model's download, only when the person taps it in ⓘ.
  final Future<String> Function()? onDeviceDownload;
  final List<String> suggestions;
  final double minHeight;

  /// The chat credits the assistant spends, when known (from the chatbots or the last answer).
  final ChatCredits? credits;
  final void Function(String request) ask;
  final void Function(int turn) undo;
  final void Function(SettingsCategory page) open;

  /// `tertiarySystemFill`: the field, the suggestions' and the changes' backgrounds.
  static const fill = CupertinoDynamicColor.withBrightness(color: Color(0x1F767680), darkColor: Color(0x3D767680));

  @override
  State<SettingsAssistantCard> createState() => _SettingsAssistantCardState();
}

class _SettingsAssistantCardState extends State<SettingsAssistantCard> with SingleTickerProviderStateMixin {
  final _request = TextEditingController();
  final _focus = FocusNode();

  /// Turns the glow and pulses the symbol, only while the model works, so an open page draws nothing.
  late final _motion = AnimationController(vsync: this, duration: const Duration(seconds: 2));
  static const _radius = 30.0;

  @override
  void initState() {
    super.initState();
    _request.addListener(() => setState(() {}));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(SettingsAssistantCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncMotion();
  }

  @override
  void dispose() {
    _motion.dispose();
    _request.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  /// It holds still with Reduce Motion (Remove animations).
  void _syncMotion() {
    if (widget.assistant.busy && !_reduceMotion) {
      if (!_motion.isAnimating) _motion.repeat();
    } else if (_motion.isAnimating || _motion.value != 0) {
      _motion
        ..stop()
        ..value = 0;
    }
  }

  void _send() {
    final text = _request.text.trim();
    if (text.isEmpty || widget.assistant.busy) return;
    _request.clear();
    _focus.unfocus();
    widget.ask(text);
  }

  @override
  Widget build(BuildContext context) {
    final turns = widget.assistant.turns;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: _withInfo(
        CustomPaint(
          key: const Key('settings.assistant'),
          foregroundPainter: _GlowPainter(
            repaint: _motion,
            colors: [
              for (final color in [SystemColors.blue, SystemColors.purple, SystemColors.pink, SystemColors.orange, SystemColors.cyan, SystemColors.blue])
                color.resolveFrom(context),
            ],
            radius: _radius,
          ),
          child: Container(
            constraints: BoxConstraints(minHeight: widget.minHeight),
            decoration: BoxDecoration(color: FormColors.listRow.resolveFrom(context), borderRadius: const BorderRadius.all(Radius.circular(_radius))),
            padding: const EdgeInsets.all(20),
            child: IntrinsicHeight(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 28),
                  _header(context),
                  const _FlexibleGap(),
                  if (turns.isEmpty) _suggestionList(context) else _conversation(context, turns.length > 2 ? turns.sublist(turns.length - 2) : turns),
                  const _FlexibleGap(),
                  _composer(context),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The card with ⓘ at its top-right corner, where the explanation and credits wait instead of taking room below.
  Widget _withInfo(Widget card) => Stack(
    children: [
      card,
      Positioned(
        top: 10,
        right: 10,
        child: SettingsAssistantInfoButton(
          credits: widget.credits,
          onDevice: widget.onDevice,
          status: widget.onDeviceStatus,
          download: widget.onDeviceDownload,
        ),
      ),
    ],
  );

  static Widget _symbol(double size) => ShaderMask(
    blendMode: BlendMode.srcIn,
    shaderCallback: (bounds) => LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [SystemColors.orange.color, SystemColors.pink.color, SystemColors.purple.color, SystemColors.blue.color],
    ).createShader(bounds),
    child: Icon(CupertinoIcons.sparkles, size: size, color: CupertinoColors.white),
  );

  Widget _header(BuildContext context) => Column(
    children: [
      ExcludeSemantics(
        child: AnimatedBuilder(
          animation: _motion,
          builder: (context, child) =>
              Opacity(opacity: widget.assistant.busy ? 0.55 + 0.45 * (0.5 + 0.5 * math.cos(_motion.value * 4 * math.pi)) : 1, child: child),
          child: _symbol(52),
        ),
      ),
      const SizedBox(height: 10),
      Text(
        L10n.text('Settings Assistant'),
        textAlign: TextAlign.center,
        style: TegnalType.style(28, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
      ),
      const SizedBox(height: 10),
      Text(
        L10n.text('Tell me how you’d like TEGNAL to work, and I’ll change the settings for you.'),
        textAlign: TextAlign.center,
        style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context)),
      ),
    ],
  );

  Widget _suggestionList(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, text) in widget.suggestions.indexed)
          Padding(
            padding: EdgeInsets.only(top: index == 0 ? 0 : 10),
            child: CupertinoButton.tinted(
              key: const Key('settings.assistant.suggestion'),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              borderRadius: const BorderRadius.all(Radius.circular(14)),
              onPressed: () => widget.ask(text),
              child: Row(
                children: [
                  Icon(CupertinoIcons.sparkles, size: 17, color: tint),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(text, style: TegnalType.style(17, color: tint)),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// The two latest requests; older ones leave the card.
  Widget _conversation(BuildContext context, List<SettingsAssistantTurn> turns) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (index, turn) in turns.indexed)
        Padding(
          key: ValueKey(turn.id),
          padding: EdgeInsets.only(top: index == 0 ? 0 : 18),
          child: _turn(context, turn),
        ),
    ],
  );

  Widget _turn(BuildContext context, SettingsAssistantTurn turn) {
    final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final tint = TegnalColors.tint.resolveFrom(context);
    final fill = SettingsAssistantCard.fill.resolveFrom(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(left: 48),
            child: DecoratedBox(
              key: const Key('settings.assistant.request'),
              decoration: BoxDecoration(color: tint, borderRadius: const BorderRadius.all(Radius.circular(18))),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                child: Text(turn.request, style: TegnalType.style(17, color: CupertinoColors.white)),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        if (turn.pending)
          Row(
            children: [
              const CupertinoActivityIndicator(radius: 9),
              const SizedBox(width: 8),
              Text(L10n.text('assistant.working'), style: TegnalType.style(17, color: secondary)),
            ],
          )
        else ...[
          Row(
            key: const Key('settings.assistant.reply'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: turn.failed
                    ? Icon(CupertinoIcons.exclamationmark_triangle_fill, size: 18, color: SystemColors.orange.resolveFrom(context))
                    : _symbol(18),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ChatInlineText(
                  text: turn.reply,
                  style: TegnalType.style(17, color: label),
                  tint: tint,
                ),
              ),
            ],
          ),
          if (SettingsAssistant.caption(turn) case final caption?) ...[
            const SizedBox(height: 6),
            Row(
              key: const Key('settings.assistant.caption'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(CupertinoIcons.device_phone_portrait, size: 13, color: secondary),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(caption, style: TegnalType.style(12, color: secondary)),
                ),
              ],
            ),
          ],
          if (turn.changes.isNotEmpty) ...[
            const SizedBox(height: 10),
            DecoratedBox(
              decoration: BoxDecoration(color: fill, borderRadius: const BorderRadius.all(Radius.circular(14))),
              child: Column(
                children: [
                  for (final (index, change) in turn.changes.indexed) ...[
                    if (index > 0) Container(height: 0.5, margin: const EdgeInsets.only(left: 14), color: TegnalColors.separator.resolveFrom(context)),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(change.title, style: _struck(TegnalType.style(15, color: label), turn.undone)),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              '${change.from} → ${change.to}',
                              textAlign: TextAlign.end,
                              style: _struck(TegnalType.style(15, color: secondary), turn.undone),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),
            _smallButton(
              context,
              key: const Key('settings.assistant.undo'),
              icon: Icon(CupertinoIcons.arrow_uturn_left, size: 15, color: turn.undone ? TegnalColors.tertiaryLabel.resolveFrom(context) : tint),
              label: L10n.text(turn.undone ? 'Undone' : 'Undo'),
              onPressed: turn.undone ? null : () => widget.undo(turn.id),
            ),
          ],
          if (turn.open case final page?) ...[
            const SizedBox(height: 10),
            _smallButton(
              context,
              key: const Key('settings.assistant.open'),
              icon: SettingsIconTile(tint: page.tint.resolveFrom(context), glyph: page.glyph, size: 20),
              label: L10n.text('Open %@', [page.title]),
              onPressed: () => widget.open(page),
            ),
          ],
        ],
      ],
    );
  }

  static TextStyle _struck(TextStyle style, bool undone) => undone ? style.copyWith(decoration: TextDecoration.lineThrough) : style;

  /// A small bordered button, as iOS draws `.bordered` with `.controlSize(.small)`.
  Widget _smallButton(BuildContext context, {required Key key, required Widget icon, required String label, required VoidCallback? onPressed}) =>
      CupertinoButton.tinted(
        key: key,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        minimumSize: const Size(0, 30),
        borderRadius: const BorderRadius.all(Radius.circular(999)),
        onPressed: onPressed,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            icon,
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                style: TegnalType.style(
                  15,
                  color: onPressed == null ? TegnalColors.tertiaryLabel.resolveFrom(context) : TegnalColors.tint.resolveFrom(context),
                ),
              ),
            ),
          ],
        ),
      );

  Widget _composer(BuildContext context) {
    final enabled = _request.text.trim().isNotEmpty && !widget.assistant.busy;
    final label = TegnalColors.label.resolveFrom(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: CupertinoTextField(
            key: const Key('settings.assistant.field'),
            controller: _request,
            focusNode: _focus,
            placeholder: L10n.text('Ask for a change'),
            minLines: 1,
            maxLines: 4,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _send(),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            style: TegnalType.style(17, color: label),
            placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
            decoration: BoxDecoration(color: SettingsAssistantCard.fill.resolveFrom(context), borderRadius: const BorderRadius.all(Radius.circular(22))),
          ),
        ),
        const SizedBox(width: 10),
        // The send button keeps its look and is as tall as the one-line field, bottom-aligned as the field grows.
        Semantics(
          label: L10n.text('assistant.ask'),
          button: true,
          enabled: enabled,
          excludeSemantics: true,
          child: CupertinoButton(
            key: const Key('settings.assistant.send'),
            padding: EdgeInsets.zero,
            minimumSize: const Size(44, 44),
            onPressed: enabled ? _send : null,
            child: Icon(
              CupertinoIcons.arrow_up_circle_fill,
              size: 44,
              color: enabled ? TegnalColors.tint.resolveFrom(context) : TegnalColors.tertiaryLabel.resolveFrom(context),
            ),
          ),
        ),
      ],
    );
  }
}

/// ⓘ at the assistant card's corner, as Settings' other ⓘ buttons look (`FormHelpButton`): where answers come from, what
/// they spend and the credits left, and where Gemini Nano runs, Use On-Device AI Only. A model that still needs its
/// download offers it here, and only here.
class SettingsAssistantInfoButton extends StatelessWidget {
  const SettingsAssistantInfoButton({super.key, this.credits, this.onDevice, this.status, this.download});
  final ChatCredits? credits;
  final String? onDevice;
  final Future<String> Function()? status;
  final Future<String> Function()? download;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: L10n.text('About %@', [L10n.text('Settings Assistant')]),
    excludeSemantics: true,
    child: GestureDetector(
      key: const Key('settings.assistant.info'),
      behavior: HitTestBehavior.opaque,
      onTap: () => showCupertinoDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (context) => _SettingsAssistantInfo(credits: credits, onDevice: onDevice, status: status, download: download),
      ),
      child: SizedBox.square(
        dimension: 32,
        child: Icon(CupertinoIcons.info_circle, size: 20, color: TegnalColors.tint.resolveFrom(context).withValues(alpha: 0.6)),
      ),
    ),
  );
}

class _SettingsAssistantInfo extends StatefulWidget {
  const _SettingsAssistantInfo({this.credits, this.onDevice, this.status, this.download});
  final ChatCredits? credits;
  final String? onDevice;
  final Future<String> Function()? status;
  final Future<String> Function()? download;

  @override
  State<_SettingsAssistantInfo> createState() => _SettingsAssistantInfoState();
}

class _SettingsAssistantInfoState extends State<_SettingsAssistantInfo> {
  /// The model's status (`AITranslationModel`), null while asking; asking never downloads.
  String? _status;

  @override
  void initState() {
    super.initState();
    if (widget.onDevice != null && widget.status != null) {
      widget.status!().then((status) {
        if (mounted) setState(() => _status = status);
      });
    }
  }

  Future<void> _download() async {
    final download = widget.download;
    if (download == null) return;
    setState(() => _status = AITranslationModel.downloading);
    final status = await download();
    if (mounted) setState(() => _status = status);
  }

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context), label = TegnalColors.label.resolveFrom(context);
    final name = widget.onDevice;
    final status = _status;
    final shown = name != null && status != null && status != AITranslationModel.unavailable;
    final available = status == AITranslationModel.available;
    return TegnalAlertDialog(
      title: Text(L10n.text('Settings Assistant')),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(L10n.text('assistant.footer')),
          if (widget.credits case final credits?) ...[
            const SizedBox(height: 6),
            Text(
              L10n.text('assistant.creditsLeft', [ChatFormat.count(credits.left)]),
              key: const Key('settings.assistant.credits'),
              style: TextStyle(color: secondary, fontFeatures: const [ui.FontFeature.tabularFigures()]),
            ),
          ],
          if (shown) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Text(
                    L10n.text('assistant.onDeviceOnly'),
                    textAlign: TextAlign.start,
                    style: TegnalType.style(15, color: label),
                  ),
                ),
                CupertinoSwitch(
                  key: const Key('settings.assistant.onDeviceOnly'),
                  value: available && SettingsOnDeviceOnly.value,
                  onChanged: available ? (on) => setState(() => SettingsOnDeviceOnly.value = on) : null,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              L10n.text(available ? 'assistant.onDeviceOnly.footer' : 'assistant.onDevice.downloadNote', [name]),
              textAlign: TextAlign.start,
              style: TegnalType.style(13, color: secondary),
            ),
            if (status == AITranslationModel.downloadable)
              CupertinoButton(
                key: const Key('settings.assistant.onDeviceDownload'),
                padding: const EdgeInsets.only(top: 8),
                minimumSize: const Size(0, 32),
                onPressed: _download,
                child: Text(L10n.text('assistant.onDevice.download', [name]), style: TegnalType.style(15, color: TegnalColors.tint.resolveFrom(context))),
              ),
            if (status == AITranslationModel.downloading) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const CupertinoActivityIndicator(radius: 8),
                  const SizedBox(width: 6),
                  Flexible(child: Text(L10n.text('assistant.onDevice.downloading', [name]), style: TegnalType.style(13, color: secondary))),
                ],
              ),
            ],
          ],
        ],
      ),
      actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('Done')))],
    );
  }
}

/// At least 20 pt, and whatever room the card's minimum height leaves.
class _FlexibleGap extends StatelessWidget {
  const _FlexibleGap();

  @override
  Widget build(BuildContext context) => Expanded(
    child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 20), child: const SizedBox.shrink()),
  );
}

/// The card's border: a thin ring in the glow's colors with a soft halo, turning only while the model works.
class _GlowPainter extends CustomPainter {
  _GlowPainter({required this.repaint, required this.colors, required this.radius}) : super(repaint: repaint);
  final Animation<double> repaint;
  final List<Color> colors;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shader = SweepGradient(colors: colors, transform: GradientRotation(repaint.value * 2 * math.pi)).createShader(rect);
    final halo = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..shader = shader
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7);
    canvas.saveLayer(rect.inflate(30), Paint()..color = const Color(0x8C000000));
    canvas.drawRRect(RRect.fromRectAndRadius(rect.deflate(4), Radius.circular(radius - 4)), halo);
    canvas.restore();
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..shader = shader;
    canvas.drawRRect(RRect.fromRectAndRadius(rect.deflate(1), Radius.circular(radius - 1)), ring);
  }

  @override
  bool shouldRepaint(_GlowPainter oldDelegate) => oldDelegate.colors != colors || oldDelegate.radius != radius;
}
