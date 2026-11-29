import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../core/chat/chat_models.dart';
import '../../core/support/l10n.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../lab/lab_shop_views.dart' show LabShopStyle;

// The small pieces the chatbot screens share, drawn as `ChatViews.swift` draws them.

/// iOS grouped colors the chat uses.
abstract final class ChatColors {
  /// `systemGroupedBackground`.
  static const background = CupertinoDynamicColor.withBrightness(color: Color(0xFFF2F2F7), darkColor: Color(0xFF000000));

  /// `secondarySystemGroupedBackground`: bubbles, cards, the panel.
  static const surface = CupertinoDynamicColor.withBrightness(color: Color(0xFFFFFFFF), darkColor: Color(0xFF1C1C1E));

  /// `tertiarySystemFill`.
  static const fill = CupertinoDynamicColor.withBrightness(color: Color(0x1F767680), darkColor: Color(0x3D767680));

  /// A prominent button that cannot be pressed now.
  static const disabledProminent = CupertinoDynamicColor.withBrightness(color: Color(0x29787880), darkColor: Color(0xFF0E0E10));

  /// `.bar`: the input bar's material.
  static const bar = CupertinoDynamicColor.withBrightness(color: Color(0xF0F9F9F9), darkColor: Color(0xF0161618));

  static Color hex(String? value) => Color(0xFF000000 | (int.tryParse(value ?? '', radix: 16) ?? 0x5856D6));

  /// A bot's colour, its accent everywhere it shows.
  static Color of(ChatBot bot) => hex(bot.color ?? '5856D6');
}

/// The first letter of a name, as `String(name.prefix(1))` gives it.
String chatInitial(String name) => name.characters.isEmpty ? '' : name.characters.first;

/// A capsule button tinted with the bot's colour: `.bordered` (a light tint), `.borderedProminent` (filled) or plain.
class ChatButton extends StatelessWidget {
  const ChatButton({
    super.key,
    required this.title,
    required this.tint,
    this.onPressed,
    this.icon,
    this.prominent = false,
    this.small = false,
    this.expand = false,
    this.height,
  });
  final String title;
  final Color tint;
  final IconData? icon;
  final bool prominent;
  final bool small;
  final bool expand;
  final double? height;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final foreground = !enabled ? TegnalColors.tertiaryLabel.resolveFrom(context) : (prominent ? const Color(0xFFFFFFFF) : tint);
    final fill = !enabled ? ChatColors.fill.resolveFrom(context) : (prominent ? tint : tint.withValues(alpha: 0.18));
    final size = small ? 15.0 : 17.0;
    return Semantics(
      button: true,
      enabled: enabled,
      label: title,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: Container(
          height: height ?? (small ? 30 : 44),
          padding: EdgeInsets.symmetric(horizontal: small ? 11 : 16),
          decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
          child: Row(
            mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[Icon(icon, size: size, color: foreground), SizedBox(width: small ? 5 : 7)],
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(size, weight: FontWeight.w600, color: foreground),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A round icon button: `.buttonBorderShape(.circle)` bordered or prominent.
class ChatCircleButton extends StatelessWidget {
  const ChatCircleButton({
    super.key,
    required this.icon,
    required this.label,
    required this.tint,
    this.onPressed,
    this.prominent = false,
    this.size = 44,
    this.iconSize = 17,
  });
  final IconData icon;
  final String label;
  final Color tint;
  final bool prominent;
  final double size;
  final double iconSize;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final foreground = !enabled ? TegnalColors.tertiaryLabel.resolveFrom(context) : (prominent ? const Color(0xFFFFFFFF) : tint);
    final fill = !enabled
        ? (prominent ? ChatColors.disabledProminent : ChatColors.fill).resolveFrom(context)
        : (prominent ? tint : tint.withValues(alpha: 0.18));
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
          child: Icon(icon, size: iconSize, color: foreground, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

/// A reply button: tinted outline, filled once chosen.
class ChatChip extends StatelessWidget {
  const ChatChip({super.key, required this.text, required this.tint, this.selected = false, this.enabled = true, this.onPressed});
  final String text;
  final Color tint;
  final bool selected;
  final bool enabled;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    enabled: enabled,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? onPressed : null,
      child: Opacity(
        opacity: enabled || selected ? 1 : 0.45,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: ShapeDecoration(
            color: selected ? tint : tint.withValues(alpha: 0.12),
            shape: StadiumBorder(
              side: BorderSide(color: tint.withValues(alpha: selected ? 0 : 0.35)),
            ),
          ),
          child: Text(
            text,
            style: TegnalType.style(15, weight: FontWeight.w600, color: selected ? const Color(0xFFFFFFFF) : tint),
          ),
        ),
      ),
    ),
  );
}

/// A small capsule label: 베타, 테스터.
class ChatBadge extends StatelessWidget {
  const ChatBadge({super.key, required this.text, required this.color, this.filled = false});
  final String text;
  final Color color;
  final bool filled;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.symmetric(horizontal: filled ? 7 : 6, vertical: filled ? 3 : 2),
    decoration: ShapeDecoration(color: filled ? color : color.withValues(alpha: 0.14), shape: const StadiumBorder()),
    child: Text(
      text,
      style: TegnalType.style(11, weight: FontWeight.w700, color: filled ? const Color(0xFFFFFFFF) : color),
    ),
  );
}

class ChatBetaBadge extends StatelessWidget {
  const ChatBetaBadge({super.key});
  @override
  Widget build(BuildContext context) => ChatBadge(text: L10n.text('chat.beta'), color: SystemColors.indigo.resolveFrom(context));
}

/// On a tester (unsafe) bot, open only on devices that entered the invite code.
class ChatTesterBadge extends StatelessWidget {
  const ChatTesterBadge({super.key});
  @override
  Widget build(BuildContext context) => ChatBadge(text: L10n.text('chat.tester'), color: SystemColors.orange.resolveFrom(context));
}

/// A picture from the network, filling its frame once loaded. The debug fixtures' made-up host is drawn instead.
class ChatRemoteImage extends StatelessWidget {
  const ChatRemoteImage({super.key, required this.url, this.fit = BoxFit.cover});
  final Uri url;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    if (url.host == ChatFixtureHost.name) return ChatFixturePicture(name: url.pathSegments.lastOrNull ?? '');
    return Image.network(
      url.toString(),
      fit: fit,
      width: double.infinity,
      height: double.infinity,
      gaplessPlayback: true,
      frameBuilder: (context, child, frame, synchronous) =>
          synchronous ? child : AnimatedOpacity(opacity: frame == null ? 0 : 1, duration: const Duration(milliseconds: 200), child: child),
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }
}

/// A drawn picture for fixtures, so screens can be checked without the network (as `ChatPictureCache.fixture`).
class ChatFixturePicture extends StatelessWidget {
  const ChatFixturePicture({super.key, required this.name, this.aspectRatio});
  final String name;
  final double? aspectRatio;

  @override
  Widget build(BuildContext context) {
    const hues = [0.58, 0.08, 0.83, 0.33, 0.12];
    final hue = hues[name.codeUnits.fold(0, (a, b) => a + b) % hues.length] * 360;
    final picture = CustomPaint(
      painter: _FixturePainter(HSVColor.fromAHSV(1, hue, 0.45, 0.85).toColor(), HSVColor.fromAHSV(1, hue, 0.6, 0.6).toColor()),
      child: const SizedBox.expand(),
    );
    return aspectRatio == null ? picture : AspectRatio(aspectRatio: aspectRatio!, child: picture);
  }
}

class _FixturePainter extends CustomPainter {
  _FixturePainter(this.light, this.dark);
  final Color light;
  final Color dark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = light);
    // The 900 × 600 drawing, filling the frame as `scaledToFill` would.
    final scale = math.max(size.width / 900, size.height / 600);
    canvas.save();
    canvas.translate((size.width - 900 * scale) / 2, (size.height - 600 * scale) / 2);
    canvas.scale(scale);
    final paint = Paint()..color = dark;
    canvas.drawOval(const Rect.fromLTWH(330, 140, 240, 240), paint);
    canvas.drawRect(const Rect.fromLTWH(250, 400, 400, 200), paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FixturePainter old) => old.light != light || old.dark != dark;
}

/// A bot's picture, or its colour with the first letter of its name while there is none.
class ChatAvatar extends StatelessWidget {
  const ChatAvatar({super.key, required this.bot, this.size = 36});
  final ChatBot bot;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = ChatColors.of(bot);
    return ExcludeSemantics(
      child: ClipOval(
        child: SizedBox.square(
          dimension: size,
          child: Stack(
            fit: StackFit.expand,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: [color.withValues(alpha: 0.8), color], begin: Alignment.topLeft, end: Alignment.bottomRight),
                ),
              ),
              Center(
                child: Text(
                  chatInitial(bot.name.text),
                  style: TegnalType.style(size * 0.42, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)).copyWith(letterSpacing: 0, height: 1),
                ),
              ),
              if (bot.avatarURL case final url?) ChatRemoteImage(url: url),
            ],
          ),
        ),
      ),
    );
  }
}

/// The card's picture: the bot's avatar filling it, or its colour as a deep gradient under a soft light with its initial
/// large and a faint echo of a speech bubble, so a bot without a picture still looks made on purpose.
class ChatBotCover extends StatelessWidget {
  const ChatBotCover({super.key, required this.bot});
  final ChatBot bot;

  @override
  Widget build(BuildContext context) {
    final color = ChatColors.of(bot);
    final hex = bot.color ?? '5856D6';
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final side = constraints.maxWidth;
          return Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.hardEdge,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [LabShopStyle.shade(hex, 0.25), color, LabShopStyle.shade(hex, -0.5)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.6, -0.8),
                    radius: 1.0,
                    colors: [const Color(0xFFFFFFFF).withValues(alpha: 0.3), const Color(0x00FFFFFF)],
                  ),
                ),
              ),
              Positioned(
                left: side * 0.32 - side * 0.05,
                top: side * 0.05 + side * 0.18,
                child: Transform.rotate(
                  angle: -12 * math.pi / 180,
                  child: Icon(CupertinoIcons.bubble_left_fill, size: side * 0.9, color: const Color(0xFFFFFFFF).withValues(alpha: 0.07)),
                ),
              ),
              Align(
                alignment: const Alignment(0, -0.32),
                child: Text(
                  chatInitial(bot.name.text),
                  style: TegnalType.style(side * 0.42, weight: FontWeight.w900, color: const Color(0xFFFFFFFF).withValues(alpha: 0.95)).copyWith(
                    letterSpacing: 0,
                    height: 1,
                    shadows: [Shadow(color: const Color(0xFF000000).withValues(alpha: 0.2), blurRadius: 10, offset: const Offset(0, 4))],
                  ),
                ),
              ),
              if (bot.avatarURL case final url?) ChatRemoteImage(url: url),
            ],
          );
        },
      ),
    );
  }
}

/// A banner over the bot list: closed, offline, or the server's notice.
class ChatBanner extends StatelessWidget {
  const ChatBanner({super.key, required this.icon, required this.text, required this.tint});
  final IconData icon;
  final String text;
  final Color tint;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: ShapeDecoration(
      color: ChatColors.surface.resolveFrom(context),
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(16)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 19, color: tint),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(text, style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context))),
        ),
      ],
    ),
  );
}

/// Text that can be selected and copied, with the system's selection menu.
class ChatSelectable extends StatelessWidget {
  const ChatSelectable({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => SelectableRegion(
    selectionControls: cupertinoTextSelectionHandleControls,
    contextMenuBuilder: (context, state) =>
        CupertinoAdaptiveTextSelectionToolbar.buttonItems(anchors: state.contextMenuAnchors, buttonItems: state.contextMenuButtonItems),
    child: child,
  );
}

/// At most this many characters (grapheme clusters, as Swift counts them).
class ChatLengthLimit extends TextInputFormatter {
  ChatLengthLimit(this.maximum);
  final int maximum;
  @override
  TextEditingValue formatEditUpdate(TextEditingValue old, TextEditingValue value) {
    if (value.text.characters.length <= maximum) return value;
    final text = value.text.characters.take(maximum).toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}
