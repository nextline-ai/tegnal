import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/chat/chat_markdown.dart';
import '../../core/chat/chat_models.dart';
import '../../core/support/l10n.dart';
import '../design/tegnal_theme.dart';
import 'chat_kit.dart';

/// An answer drawn as Markdown (§7.7) with the bot's pictures where it wrote `<img name="…">` (§7.5).
class ChatRichText extends StatelessWidget {
  const ChatRichText({super.key, required this.text, this.images = const [], required this.tint, this.secondary = false, this.size = 17, this.color});
  final String text;
  final List<ChatBotImage> images;
  final Color tint;

  /// Narration (a start's situation) reads quieter.
  final bool secondary;

  /// The body size: 17 for answers, 16 for narration (`callout`), 15 for the play guide.
  final double size;

  /// The text colour, when not the label's.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final blocks = ChatMarkdown.blocks(ChatImageTags.hidingIncomplete(text));
    final label = color ?? (secondary ? TegnalColors.secondaryLabel : TegnalColors.label).resolveFrom(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, block) in blocks.indexed) ...[if (index > 0) const SizedBox(height: 10), _block(context, block, label)],
      ],
    );
  }

  Widget _block(BuildContext context, ChatBlock block, Color label) {
    final secondaryLabel = TegnalColors.secondaryLabel.resolveFrom(context);
    switch (block) {
      case ChatHeading(:final level, :final text):
        final style = level <= 1
            ? TegnalType.style(20, weight: FontWeight.w700, color: label)
            : level == 2
            ? TegnalType.style(17, weight: FontWeight.w600, color: label)
            : TegnalType.style(15, weight: FontWeight.w600, color: label);
        return _inline(context, text, style);
      case ChatParagraph(:final text):
        return _inline(context, text, TegnalType.style(size, color: label));
      case ChatQuote(:final text):
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: 3,
                decoration: ShapeDecoration(color: tint.withValues(alpha: 0.5), shape: const StadiumBorder()),
              ),
              const SizedBox(width: 10),
              Expanded(child: _inline(context, text, TegnalType.style(size, color: secondaryLabel))),
            ],
          ),
        );
      case ChatList(:final ordered, :final start, :final items):
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, item) in items.indexed)
              Padding(
                padding: EdgeInsets.only(top: index == 0 ? 0 : 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      ordered ? '${start + index}.' : '•',
                      style: TegnalType.style(size, color: secondaryLabel).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: _inline(context, item, TegnalType.style(size, color: label))),
                  ],
                ),
              ),
          ],
        );
      case ChatCode(:final text):
        return Container(
          width: double.infinity,
          decoration: ShapeDecoration(
            color: ChatColors.fill.resolveFrom(context),
            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(12),
            child: Text(
              ChatImageTags.plain(text),
              style: TextStyle(fontFamily: 'monospace', fontFamilyFallback: TegnalType.fallback, fontSize: 13, height: 1.35, color: label),
            ),
          ),
        );
      case ChatRule():
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Container(height: 0.5, color: TegnalColors.separator.resolveFrom(context)),
        );
    }
  }

  /// One block's text, with any pictures in it set between the lines.
  Widget _inline(BuildContext context, String text, TextStyle style) {
    final pieces = ChatImageTags.pieces(text, (name) => images.any((image) => image.name == name));
    if (pieces case [ChatTextPiece(:final text)]) return ChatInlineText(text: text, style: style, tint: tint);
    final children = <Widget>[];
    for (final piece in pieces) {
      switch (piece) {
        case ChatTextPiece(:final text):
          final trimmed = text.replaceAll(RegExp(r'^\n+|\n+$'), '');
          if (trimmed.trim().isNotEmpty) children.add(ChatInlineText(text: trimmed, style: style, tint: tint));
        case ChatImagePiece(:final name):
          if (images.where((image) => image.name == name).firstOrNull?.link case final link?) children.add(ChatBotPicture(url: link, name: name));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, child) in children.indexed) ...[if (index > 0) const SizedBox(height: 8), child],
      ],
    );
  }
}

/// Inline Markdown (bold, italics, code, links) as one text; line breaks kept.
final _hangul = RegExp('[\u1100-\u11FF\u3130-\u318F\uAC00-\uD7A3]');

class ChatInlineText extends StatelessWidget {
  const ChatInlineText({super.key, required this.text, required this.style, required this.tint});
  final String text;
  final TextStyle style;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    final spans = ChatInline.spans(text);
    return Text.rich(
      TextSpan(
        children: [
          for (final span in spans)
            TextSpan(
              // Korean wraps between words, as on iOS.
              text: L10n.keepingWords(span.text),
              style: style.copyWith(
                fontWeight: span.bold ? FontWeight.w700 : null,
                // Hangul has no italic face; iOS draws it upright, so slanting it here would differ.
                fontStyle: span.italic && !_hangul.hasMatch(span.text) ? FontStyle.italic : null,
                fontFamily: span.code ? 'monospace' : null,
                color: span.link != null ? tint : null,
              ),
            ),
        ],
      ),
      style: style,
    ).withLinks(spans);
  }
}

extension on Text {
  /// Links open in the browser when the text is tapped where one is (there is rarely more than one).
  Widget withLinks(List<ChatSpan> spans) {
    final link = spans.where((span) => span.link != null).firstOrNull?.link;
    final url = link == null ? null : Uri.tryParse(link);
    if (url == null || (url.scheme != 'https' && url.scheme != 'http')) return this;
    return GestureDetector(
      onTap: () => launchUrl(url, mode: LaunchMode.externalApplication),
      child: this,
    );
  }
}

/// A bot's picture in the conversation: fitted to the width, tap to see it whole.
class ChatBotPicture extends StatelessWidget {
  const ChatBotPicture({super.key, required this.url, required this.name});
  final Uri url;
  final String name;

  @override
  Widget build(BuildContext context) {
    final fixture = url.host == ChatFixtureHost.name;
    final Widget picture = fixture
        ? ChatFixturePicture(name: url.pathSegments.lastOrNull ?? name, aspectRatio: 1.5)
        : Image.network(
            url.toString(),
            fit: BoxFit.contain,
            loadingBuilder: (context, child, progress) => progress == null ? child : _placeholder(context, failed: false),
            errorBuilder: (context, _, _) => _placeholder(context, failed: true),
          );
    return Semantics(
      image: true,
      label: L10n.text('chat.picture', [name]),
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () => Navigator.of(context, rootNavigator: true).push(
          PageRouteBuilder<void>(
            opaque: false,
            pageBuilder: (context, _, _) => ChatPictureViewer(url: url, name: name),
            transitionsBuilder: (context, animation, _, child) => FadeTransition(opacity: animation, child: child),
          ),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: ClipRSuperellipse(borderRadius: BorderRadius.circular(14), child: picture),
        ),
      ),
    );
  }

  Widget _placeholder(BuildContext context, {required bool failed}) => Container(
    height: 180,
    decoration: ShapeDecoration(
      color: ChatColors.fill.resolveFrom(context),
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(14)),
    ),
    alignment: Alignment.center,
    child: failed ? Icon(CupertinoIcons.photo, color: TegnalColors.secondaryLabel.resolveFrom(context)) : const CupertinoActivityIndicator(),
  );
}

/// The picture on its own, to zoom in.
class ChatPictureViewer extends StatelessWidget {
  const ChatPictureViewer({super.key, required this.url, required this.name});
  final Uri url;
  final String name;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xFF000000),
    child: Stack(
      children: [
        Positioned.fill(
          child: InteractiveViewer(
            maxScale: 5,
            child: Center(
              child: Semantics(
                label: L10n.text('chat.picture', [name]),
                child: url.host == ChatFixtureHost.name
                    ? ChatFixturePicture(name: url.pathSegments.lastOrNull ?? name, aspectRatio: 1.5)
                    : Image.network(url.toString(), fit: BoxFit.contain),
              ),
            ),
          ),
        ),
        Positioned(
          right: 16,
          top: MediaQuery.paddingOf(context).top + 16,
          child: Semantics(
            button: true,
            label: L10n.text('Close'),
            excludeSemantics: true,
            child: GestureDetector(
              onTap: () => Navigator.of(context).pop(),
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: const Color(0xFFFFFFFF).withValues(alpha: 0.18), shape: BoxShape.circle),
                child: const Icon(CupertinoIcons.xmark, size: 17, color: Color(0xFFFFFFFF), fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
