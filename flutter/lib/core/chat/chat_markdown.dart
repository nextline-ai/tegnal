import 'package:collection/collection.dart';

/// One block of an answer's Markdown (§7.7).
sealed class ChatBlock {
  const ChatBlock();
}

class ChatHeading extends ChatBlock {
  const ChatHeading(this.level, this.text);
  final int level;
  final String text;
  @override
  bool operator ==(Object other) => other is ChatHeading && other.level == level && other.text == text;
  @override
  int get hashCode => Object.hash(level, text);
  @override
  String toString() => 'heading($level, $text)';
}

/// Lines kept as written: single line breaks matter in chat and role-play text.
class ChatParagraph extends ChatBlock {
  const ChatParagraph(this.text);
  final String text;
  @override
  bool operator ==(Object other) => other is ChatParagraph && other.text == text;
  @override
  int get hashCode => text.hashCode;
  @override
  String toString() => 'paragraph($text)';
}

class ChatQuote extends ChatBlock {
  const ChatQuote(this.text);
  final String text;
  @override
  bool operator ==(Object other) => other is ChatQuote && other.text == text;
  @override
  int get hashCode => text.hashCode;
  @override
  String toString() => 'quote($text)';
}

class ChatList extends ChatBlock {
  const ChatList({required this.ordered, required this.start, required this.items});
  final bool ordered;
  final int start;
  final List<String> items;
  @override
  bool operator ==(Object other) =>
      other is ChatList && other.ordered == ordered && other.start == start && const ListEquality<String>().equals(other.items, items);
  @override
  int get hashCode => Object.hash(ordered, start, Object.hashAll(items));
  @override
  String toString() => 'list($ordered, $start, $items)';
}

/// `closed` is false while the closing fence has not arrived.
class ChatCode extends ChatBlock {
  const ChatCode({required this.language, required this.text, required this.closed});
  final String language;
  final String text;
  final bool closed;
  @override
  bool operator ==(Object other) => other is ChatCode && other.language == language && other.text == text && other.closed == closed;
  @override
  int get hashCode => Object.hash(language, text, closed);
  @override
  String toString() => 'code($language, $text, $closed)';
}

class ChatRule extends ChatBlock {
  const ChatRule();
  @override
  bool operator ==(Object other) => other is ChatRule;
  @override
  int get hashCode => 0;
  @override
  String toString() => 'rule';
}

/// The Markdown an answer is drawn with (§7.7): headings, paragraphs, block quotes, lists, fenced code blocks (status
/// windows are code blocks) and rules. Inline styles (bold, italics, code, links) are [ChatInline]'s.
/// Streaming-safe: a code block still being written is a code block up to the end; nothing waits for more text.
abstract final class ChatMarkdown {
  static String _trimSpaces(String text) => text.replaceAll(RegExp(r'^[ \t]+|[ \t]+$'), '');

  static List<ChatBlock> blocks(String text) {
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    final blocks = <ChatBlock>[];
    var paragraph = <String>[];
    var i = 0;
    void flush() {
      final joined = paragraph.join('\n').replaceAll(RegExp(r'^\n+|\n+$'), '');
      if (joined.trim().isNotEmpty) blocks.add(ChatParagraph(joined));
      paragraph = [];
    }

    while (i < lines.length) {
      final line = lines[i];
      final trimmed = _trimSpaces(line);
      final fence = _fence(trimmed);
      if (fence != null) {
        flush();
        final language = trimmed.substring(fence.length).trim();
        final body = <String>[];
        var closed = false;
        i += 1;
        while (i < lines.length) {
          final inner = _trimSpaces(lines[i]);
          if (inner.startsWith(fence) && inner.replaceFirst(RegExp('^${RegExp.escape(fence[0])}+'), '').trim().isEmpty) {
            closed = true;
            i += 1;
            break;
          }
          body.add(lines[i]);
          i += 1;
        }
        blocks.add(ChatCode(language: language, text: body.join('\n'), closed: closed));
        continue;
      }
      if (trimmed.isEmpty) {
        flush();
        i += 1;
        continue;
      }
      if (_heading(trimmed) case final heading?) {
        flush();
        blocks.add(heading);
        i += 1;
        continue;
      }
      if (_isRule(trimmed)) {
        flush();
        blocks.add(const ChatRule());
        i += 1;
        continue;
      }
      if (trimmed.startsWith('>')) {
        flush();
        final quoted = <String>[];
        while (i < lines.length && _trimSpaces(lines[i]).startsWith('>')) {
          var rest = _trimSpaces(lines[i]).substring(1);
          if (rest.startsWith(' ')) rest = rest.substring(1);
          quoted.add(rest);
          i += 1;
        }
        blocks.add(ChatQuote(quoted.join('\n')));
        continue;
      }
      if (_listItem(trimmed) case final first?) {
        flush();
        final items = [first.text];
        i += 1;
        while (i < lines.length) {
          final next = lines[i];
          final nextTrimmed = _trimSpaces(next);
          final item = _listItem(nextTrimmed);
          if (item != null && item.ordered == first.ordered) {
            items.add(item.text);
            i += 1;
            continue;
          }
          // An indented line carries on the item before it.
          if (nextTrimmed.isNotEmpty && (next.startsWith('  ') || next.startsWith('\t')) && item == null) {
            items[items.length - 1] += '\n$nextTrimmed';
            i += 1;
            continue;
          }
          break;
        }
        blocks.add(ChatList(ordered: first.ordered, start: first.number, items: items));
        continue;
      }
      paragraph.add(line);
      i += 1;
    }
    flush();
    return blocks;
  }

  /// The fence of a code block still open at the end of the text, if any.
  static String? openFence(String text) {
    String? open;
    for (final line in text.replaceAll('\r\n', '\n').split('\n')) {
      final trimmed = _trimSpaces(line);
      if (open != null) {
        if (trimmed.startsWith(open) && trimmed.replaceFirst(RegExp('^${RegExp.escape(open[0])}+'), '').trim().isEmpty) open = null;
      } else if (_fence(trimmed) case final marker?) {
        open = marker;
      }
    }
    return open;
  }

  /// An answer cut off by its length limit (§8.6) may stop inside a code block: the block is closed so it draws whole.
  static String closingOpenFence(String text) {
    final open = openFence(text);
    if (open == null) return text;
    return '$text${text.endsWith('\n') ? '' : '\n'}$open';
  }

  /// The answer that continues a cut one (§8.6) carries on inside the code block the cut one left open: it is drawn
  /// with that block opened again in front, so its closing fence closes it instead of opening a new one.
  static String continuing(String text, {String? after}) {
    final open = after == null ? null : openFence(after);
    return open == null ? text : '$open\n$text';
  }

  static String? _fence(String line) {
    for (final marker in ['```', '~~~']) {
      if (line.startsWith(marker)) return RegExp('^${RegExp.escape(marker[0])}+').firstMatch(line)![0];
    }
    return null;
  }

  static ChatHeading? _heading(String line) {
    final hashes = RegExp('^#*').firstMatch(line)![0]!.length;
    if (hashes < 1 || hashes > 6) return null;
    final rest = line.substring(hashes);
    // `#hashtag` (no space after the hashes) is not a heading.
    if (rest.isNotEmpty && !rest.startsWith(' ')) return null;
    return ChatHeading(hashes, rest.trim().replaceFirst(RegExp(r'\s+#+$'), ''));
  }

  static bool _isRule(String line) {
    final compact = line.replaceAll(RegExp(r'\s'), '');
    if (compact.length < 3 || !'-*_'.contains(compact[0])) return false;
    return compact.split('').every((character) => character == compact[0]);
  }

  static ({bool ordered, int number, String text})? _listItem(String line) {
    if (line.length >= 2 && '-*+'.contains(line[0]) && line[1] == ' ') return (ordered: false, number: 1, text: line.substring(2));
    final digits = RegExp(r'^[0-9]{1,9}(?![0-9])').firstMatch(line)?[0];
    if (digits == null) return null;
    final rest = line.substring(digits.length);
    if (rest.length < 2 || (rest[0] != '.' && rest[0] != ')') || rest[1] != ' ') return null;
    return (ordered: true, number: int.tryParse(digits) ?? 1, text: rest.substring(2));
  }
}

/// A piece of an answer's text around its pictures.
sealed class ChatPiece {
  const ChatPiece();
}

class ChatTextPiece extends ChatPiece {
  const ChatTextPiece(this.text);
  final String text;
  @override
  bool operator ==(Object other) => other is ChatTextPiece && other.text == text;
  @override
  int get hashCode => text.hashCode;
  @override
  String toString() => 'text($text)';
}

class ChatImagePiece extends ChatPiece {
  const ChatImagePiece(this.name);
  final String name;
  @override
  bool operator ==(Object other) => other is ChatImagePiece && other.name == name;
  @override
  int get hashCode => name.hashCode;
  @override
  String toString() => 'image($name)';
}

/// `<img name="…">` in an answer (§7.5): split out as pictures; the text around stays.
abstract final class ChatImageTags {
  static final _pattern = RegExp(r'''<img\s+[^>]*?name\s*=\s*(?:"([^"]*)"|'([^']*)'|“([^”]*)”)[^>]*>''', caseSensitive: false);

  /// The text and pictures in order. Pictures whose name `known` does not accept are left out, and so are tags not
  /// finished yet: a trailing `<`, `<im`, `<img name="ab` while the answer streams.
  static List<ChatPiece> pieces(String text, bool Function(String name) known) {
    final shown = hidingIncomplete(text);
    final pieces = <ChatPiece>[];
    void add(String string) {
      if (string.isEmpty) return;
      if (pieces.lastOrNull case ChatTextPiece(:final text)) {
        pieces[pieces.length - 1] = ChatTextPiece(text + string);
      } else {
        pieces.add(ChatTextPiece(string));
      }
    }

    var cursor = 0;
    for (final match in _pattern.allMatches(shown)) {
      add(shown.substring(cursor, match.start));
      final name = (match[1] ?? match[2] ?? match[3] ?? '').trim();
      if (known(name)) pieces.add(ChatImagePiece(name));
      cursor = match.end;
    }
    add(shown.substring(cursor));
    return pieces;
  }

  /// The text without an image tag that has not been closed by its end.
  static String hidingIncomplete(String text) {
    final open = text.lastIndexOf('<');
    if (open < 0) return text;
    final tail = text.substring(open);
    if (tail.contains('>')) return text;
    final lower = tail.toLowerCase();
    const start = '<img';
    // `<`, `<i`, `<im`, `<img` so far, or `<img …` with no `>` yet.
    if (start.startsWith(lower) || lower.startsWith('$start ') || lower.startsWith('$start\t') || lower.startsWith('$start\n')) {
      return text.substring(0, open);
    }
    return text;
  }

  /// The text without any image tags, for screen readers and copying.
  static String plain(String text) => pieces(text, (_) => false).whereType<ChatTextPiece>().map((piece) => piece.text).join();
}

/// A run of inline text: bold, italics, inline code or a link, as `AttributedString(markdown:)` reads them inline.
class ChatSpan {
  const ChatSpan(this.text, {this.bold = false, this.italic = false, this.code = false, this.link});
  final String text;
  final bool bold;
  final bool italic;
  final bool code;
  final String? link;
  @override
  bool operator ==(Object other) =>
      other is ChatSpan && other.text == text && other.bold == bold && other.italic == italic && other.code == code && other.link == link;
  @override
  int get hashCode => Object.hash(text, bold, italic, code, link);
  @override
  String toString() => 'span($text${bold ? ' b' : ''}${italic ? ' i' : ''}${code ? ' c' : ''}${link == null ? '' : ' $link'})';
}

/// Inline Markdown (bold, italics, code, links) with line breaks kept. Markers that never close stay as written.
abstract final class ChatInline {
  static final _token = RegExp(
    r'`([^`\n]+)`|\[([^\]\n]+)\]\(([^)\s]+)\)|\*\*(?!\s)(.+?)(?<!\s)\*\*|__(?!\s)(.+?)(?<!\s)__|\*(?![\s*])([^*\n]*?[^\s*])\*|(?<![A-Za-z0-9])_([^_\n]+?)_(?![A-Za-z0-9])|\\([\\`*_\[\]()#>~-])',
  );

  static List<ChatSpan> spans(String text, {bool bold = false, bool italic = false}) {
    final spans = <ChatSpan>[];
    var cursor = 0;
    void plain(String value) {
      if (value.isEmpty) return;
      if (spans.lastOrNull case final last? when last.bold == bold && last.italic == italic && !last.code && last.link == null) {
        spans[spans.length - 1] = ChatSpan(last.text + value, bold: bold, italic: italic);
      } else {
        spans.add(ChatSpan(value, bold: bold, italic: italic));
      }
    }

    for (final match in _token.allMatches(text)) {
      plain(text.substring(cursor, match.start));
      if (match[1] != null) {
        spans.add(ChatSpan(match[1]!, bold: bold, italic: italic, code: true));
      } else if (match[2] != null) {
        spans.add(ChatSpan(match[2]!, bold: bold, italic: italic, link: match[3]));
      } else if (match[4] != null || match[5] != null) {
        for (final span in ChatInline.spans(match[4] ?? match[5]!, bold: true, italic: italic)) {
          spans.add(span);
        }
      } else if (match[6] != null || match[7] != null) {
        for (final span in ChatInline.spans(match[6] ?? match[7]!, bold: bold, italic: true)) {
          spans.add(span);
        }
      } else if (match[8] != null) {
        plain(match[8]!);
      }
      cursor = match.end;
    }
    plain(text.substring(cursor));
    return spans;
  }
}
