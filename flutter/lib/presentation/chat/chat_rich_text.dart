import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/chat/chat_markdown.dart';
import '../../core/chat/chat_models.dart';
import '../../core/support/l10n.dart';
import '../design/tegnal_theme.dart';
import 'chat_kit.dart';

/// How novel mode sets its page (§8.3).
abstract final class ChatNovelStyle {
  /// The body size before the text scale: a step above chat bubbles (17).
  static const bodySize = 18.0;

  /// Lines sit about 1.7 apart (iOS adds half the size between lines).
  static const lineHeight = 1.7;

  /// Between paragraphs: about one line.
  static const blockGap = 20.0;

  /// The widest the text runs (about 34 Hangul or 70 Latin characters a line) on tablets.
  static const measure = 640.0;

  /// Narration: a soft grey that still reads easily; dialogue is the full text colour (white in the dark).
  static const narration = CupertinoDynamicColor.withBrightness(color: Color(0x8C000000), darkColor: Color(0x99FFFFFF));
  static const dialogue = CupertinoDynamicColor.withBrightness(color: Color(0xFF000000), darkColor: Color(0xFFFFFFFF));
}

enum ChatTextStyle { chat, novel }

/// An answer drawn as Markdown (§7.7) with the bot's pictures where it wrote `<img name="…">` (§7.5). In novel style
/// (§8.3) the text is larger and airier and dialogue stands out from narration.
class ChatRichText extends StatelessWidget {
  const ChatRichText({
    super.key,
    required this.text,
    this.images = const [],
    required this.tint,
    this.secondary = false,
    this.size = 17,
    this.color,
    this.style = ChatTextStyle.chat,
  });
  final String text;
  final List<ChatBotImage> images;
  final Color tint;

  /// Narration (a start's situation) reads quieter.
  final bool secondary;

  /// The body size: 17 for answers, 16 for narration (`callout`), 15 for the play guide. Novel style uses its own.
  final double size;

  /// The text colour, when not the label's.
  final Color? color;
  final ChatTextStyle style;

  bool get _novel => style == ChatTextStyle.novel;
  double get _size => _novel ? ChatNovelStyle.bodySize : size;

  @override
  Widget build(BuildContext context) {
    final blocks = ChatMarkdown.blocks(ChatImageTags.hidingIncomplete(text));
    final label = color ?? (secondary ? TegnalColors.secondaryLabel : TegnalColors.label).resolveFrom(context);
    final gap = _novel ? ChatNovelStyle.blockGap * MediaQuery.textScalerOf(context).scale(1) : 10.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, block) in blocks.indexed) ...[if (index > 0) SizedBox(height: gap), _block(context, block, label)],
      ],
    );
  }

  TextStyle _body(Color label) => TegnalType.style(_size, color: label).copyWith(height: _novel ? ChatNovelStyle.lineHeight : null);

  Widget _block(BuildContext context, ChatBlock block, Color label) {
    final secondaryLabel = TegnalColors.secondaryLabel.resolveFrom(context);
    switch (block) {
      case ChatHeading(:final level, :final text):
        if (_novel) {
          final scale = level <= 1 ? 1.3 : (level == 2 ? 1.15 : 1.0);
          return Padding(
            padding: EdgeInsets.only(top: level <= 2 ? _size * 0.4 : 0),
            child: _inline(context, text, TegnalType.style(_size * scale, weight: FontWeight.w600, color: label).copyWith(height: 1.4), plain: true),
          );
        }
        final style = level <= 1
            ? TegnalType.style(20, weight: FontWeight.w700, color: label)
            : level == 2
            ? TegnalType.style(17, weight: FontWeight.w600, color: label)
            : TegnalType.style(15, weight: FontWeight.w600, color: label);
        return _inline(context, text, style);
      case ChatParagraph(:final text):
        return _inline(context, text, _body(label));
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
              Expanded(child: _inline(context, text, _body(secondaryLabel), plain: true)),
            ],
          ),
        );
      case ChatList(:final ordered, :final start, :final items):
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, item) in items.indexed)
              Padding(
                padding: EdgeInsets.only(top: index == 0 ? 0 : (_novel ? 8 : 4)),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(ordered ? '${start + index}.' : '•', style: _body(secondaryLabel).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                    const SizedBox(width: 8),
                    Expanded(child: _inline(context, item, _body(label))),
                  ],
                ),
              ),
          ],
        );
      case ChatCode(:final text) when _novel:
        // On the novel page a status window wraps: its lines are short prose, and sideways scrolling hides them.
        return Container(
          key: const Key('chat.codeBlock'),
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: ShapeDecoration(
            color: ChatColors.fill.resolveFrom(context),
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: tint.withValues(alpha: 0.25)),
            ),
          ),
          child: Text(
            L10n.keepingWords(ChatImageTags.plain(text)),
            style: TextStyle(
              fontFamily: 'monospace',
              fontFamilyFallback: TegnalType.fallback,
              fontSize: _size * 0.8,
              height: 1.2 + 3 / (_size * 0.8),
              color: TegnalColors.label.resolveFrom(context),
            ),
          ),
        );
      case ChatCode(:final text):
        // Status windows in a chat bubble keep their columns and scroll sideways.
        return Container(
          key: const Key('chat.codeBlock'),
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
        if (_novel) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Center(
              child: Text('⁂', style: TegnalType.style(_size, color: TegnalColors.tertiaryLabel.resolveFrom(context))),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Container(height: 0.5, color: TegnalColors.separator.resolveFrom(context)),
        );
    }
  }

  /// One block's text, with any pictures in it set between the lines. In novel style dialogue and narration are coloured
  /// apart, unless [plain] (headings, quotes) or the text is [secondary].
  Widget _inline(BuildContext context, String text, TextStyle style, {bool plain = false}) {
    final colours = _novel && !plain && !secondary
        ? (dialogue: ChatNovelStyle.dialogue.resolveFrom(context), narration: ChatNovelStyle.narration.resolveFrom(context))
        : null;
    Widget line(String text) => ChatInlineText(text: text, style: style, tint: tint, novel: colours);
    final pieces = ChatImageTags.pieces(text, (name) => images.any((image) => image.name == name));
    if (pieces case [ChatTextPiece(:final text)]) return line(text);
    final children = <Widget>[];
    for (final piece in pieces) {
      switch (piece) {
        case ChatTextPiece(:final text):
          final trimmed = text.replaceAll(RegExp(r'^\n+|\n+$'), '');
          if (trimmed.trim().isNotEmpty) children.add(line(trimmed));
        case ChatImagePiece(:final name):
          if (images.where((image) => image.name == name).firstOrNull?.link case final link?) children.add(ChatBotPicture(url: link, name: name));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, child) in children.indexed) ...[if (index > 0) SizedBox(height: _novel ? 14 : 8), child],
      ],
    );
  }
}

/// Inline Markdown (bold, italics, code, links) as one text; line breaks kept.
final _hangul = RegExp('[ᄀ-ᇿ㄰-㆏가-힣]');

class ChatInlineText extends StatelessWidget {
  const ChatInlineText({super.key, required this.text, required this.style, required this.tint, this.novel});
  final String text;
  final TextStyle style;
  final Color tint;

  /// Novel mode: dialogue and narration colours ([ChatNovel]), read on the text as drawn (Markdown marks gone).
  final ({Color dialogue, Color narration})? novel;

  /// The spans, each cut where dialogue and narration meet, with the colour of each part (null: the style's own).
  static List<(ChatSpan, bool?)> coloured(List<ChatSpan> spans, {required bool novel}) {
    if (!novel) return [for (final span in spans) (span, null)];
    final flags = ChatNovel.flags(spans.map((span) => span.text).join());
    final out = <(ChatSpan, bool?)>[];
    var index = 0;
    for (final span in spans) {
      final buffer = StringBuffer();
      bool? current;
      for (final ch in span.text.characters) {
        final dialogue = flags[index++];
        if (current != null && current != dialogue) {
          out.add((ChatSpan(buffer.toString(), bold: span.bold, italic: span.italic, code: span.code, link: span.link), current));
          buffer.clear();
        }
        current = dialogue;
        buffer.write(ch);
      }
      if (current != null) out.add((ChatSpan(buffer.toString(), bold: span.bold, italic: span.italic, code: span.code, link: span.link), current));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final spans = ChatInline.spans(text);
    final novel = this.novel;
    return Text.rich(
      TextSpan(
        children: [
          for (final (span, dialogue) in coloured(spans, novel: novel != null))
            TextSpan(
              // Korean wraps between words, as on iOS.
              text: L10n.keepingWords(span.text),
              style: style.copyWith(
                fontWeight: span.bold ? FontWeight.w700 : null,
                // Hangul has no italic face; iOS draws it upright, so slanting it here would differ.
                fontStyle: span.italic && !_hangul.hasMatch(span.text) ? FontStyle.italic : null,
                fontFamily: span.code ? 'monospace' : null,
                color: span.link != null ? tint : (dialogue == null || novel == null ? null : (dialogue ? novel.dialogue : novel.narration)),
              ),
            ),
        ],
      ),
      style: style,
    ).withLinks(spans);
  }
}

/// Novel mode: what the user said, as a quiet inset line between the paragraphs.
class ChatNovelUserLine extends StatelessWidget {
  const ChatNovelUserLine({super.key, required this.text, required this.tint});
  final String text;
  final Color tint;

  @override
  Widget build(BuildContext context) => Semantics(
    key: const Key('chat.novel.user'),
    label: '${L10n.text('chat.you')}: $text',
    excludeSemantics: true,
    child: Padding(
      padding: const EdgeInsets.only(left: 14, top: 2, bottom: 2),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 2.5,
              decoration: ShapeDecoration(color: tint.withValues(alpha: 0.55), shape: const StadiumBorder()),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ChatSelectable(
                child: ChatInlineText(
                  text: text,
                  style: TegnalType.style(16, color: TegnalColors.secondaryLabel.resolveFrom(context)).copyWith(height: 1.2 + 3 / 16),
                  tint: tint,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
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
