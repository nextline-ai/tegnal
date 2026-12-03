import 'dart:convert';

import 'video_models.dart';

/// Text tools the video readers share, ported from `VideoMarkup.swift`: matching pieces of a page, its
/// tags' attributes, entities, and embedded JSON. Only inert text is taken out; no remote markup or
/// script is run.
abstract final class VideoMarkup {
  static final _expressions = <String, RegExp>{};

  /// Patterns match without minding case, and `.` crosses lines, as the iOS readers' do.
  static RegExp expression(String pattern) => _expressions[pattern] ??= RegExp(pattern, caseSensitive: false, dotAll: true);

  /// Every match with its groups; a group that took no part is "".
  static List<List<String>> matches(String pattern, String string) => [
    for (final match in expression(pattern).allMatches(string)) [for (var index = 0; index <= match.groupCount; index++) match.group(index) ?? ''],
  ];

  /// The first group of the first match.
  static String? first(String pattern, String string) {
    final match = expression(pattern).firstMatch(string);
    if (match == null || match.groupCount < 1) return null;
    return match.group(1);
  }

  static List<({int start, int end})> ranges(String pattern, String string) => [
    for (final match in expression(pattern).allMatches(string)) (start: match.start, end: match.end),
  ];

  /// Cuts the text at every opening tag that matches: each piece is the tag and what follows up to the next one.
  static List<({String tag, String body})> pieces(String string, {required String opening}) {
    final starts = ranges(opening, string);
    return [
      for (final (index, range) in starts.indexed)
        (tag: string.substring(range.start, range.end), body: string.substring(range.end, index + 1 < starts.length ? starts[index + 1].start : string.length)),
    ];
  }

  /// What follows the first opening tag that matches, up to the nearest of the end marks.
  static String? block(String html, {required String opening, required List<String> until, int limit = 4000}) {
    final found = ranges(opening, html).firstOrNull;
    if (found == null) return null;
    final rest = html.substring(found.end);
    final ends = [
      for (final mark in until)
        if (rest.indexOf(mark) case final index when index >= 0) index,
    ];
    final end = ends.isEmpty ? (limit < rest.length ? limit : rest.length) : ends.reduce((a, b) => a < b ? a : b);
    return rest.substring(0, end);
  }

  static Map<String, String> attributes(String tag) {
    final result = <String, String>{};
    for (final m in matches(r'''([a-z0-9_:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')''', tag)) {
      final name = m[1].toLowerCase();
      // A tag that repeats an attribute means its first one, as browsers read it.
      result.putIfAbsent(name, () => decode(m[2].isEmpty ? m[3] : m[2]));
    }
    return result;
  }

  static const _entities = {
    'amp': '&',
    'quot': '"',
    'apos': "'",
    'lt': '<',
    'gt': '>',
    'nbsp': ' ',
    'rsquo': '’',
    'lsquo': '‘',
    'rdquo': '”',
    'ldquo': '“',
    'hellip': '…',
    'ndash': '–',
    'mdash': '—',
    'copy': '©',
    'reg': '®',
    'trade': '™',
    'comma': ',',
    'period': '.',
    'colon': ':',
    'excl': '!',
    'quest': '?',
    'num': '#',
    'lpar': '(',
    'rpar': ')',
  };

  /// Turns "&amp;", "&#39;" and "&#x27;" back into their characters, each once.
  static String decode(String value) {
    if (!value.contains('&')) return value;
    return value.replaceAllMapped(expression(r'&(#x[0-9a-f]+|#[0-9]+|[a-z]+);'), (match) {
      final name = match.group(1)!.toLowerCase();
      String? replacement;
      if (name.startsWith('#x')) {
        replacement = _scalar(int.tryParse(name.substring(2), radix: 16));
      } else if (name.startsWith('#')) {
        replacement = _scalar(int.tryParse(name.substring(1)));
      } else {
        replacement = _entities[name];
      }
      return replacement ?? match.group(0)!;
    });
  }

  static String? _scalar(int? code) {
    if (code == null || code < 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) return null;
    return String.fromCharCode(code);
  }

  /// The words of a piece of markup: tags out, entities decoded, runs of blanks made one.
  static String plainText(String text) => decode(text.replaceAll(RegExp(r'<[^>]*>'), ' ')).replaceAll(RegExp(r'\s+'), ' ').trim();

  /// The text from an opening bracket (`{` or `[`) to the one that closes it, minding brackets inside quoted text.
  static String? balanced(String text, int start) {
    if (start >= text.length) return null;
    final open = text.codeUnitAt(start);
    final close = open == 0x5B ? 0x5D : 0x7D;
    var depth = 0;
    int? quote;
    var escaping = false;
    for (var index = start; index < text.length; index++) {
      final unit = text.codeUnitAt(index);
      if (quote != null) {
        if (escaping) {
          escaping = false;
        } else if (unit == 0x5C) {
          escaping = true;
        } else if (unit == quote) {
          quote = null;
        }
      } else if (unit == 0x22) {
        quote = unit;
      } else if (unit == open) {
        depth++;
      } else if (unit == close) {
        depth--;
        if (depth == 0) return text.substring(start, index + 1);
      }
    }
    return null;
  }

  /// The JSON value written right after the first match of [pattern] (which ends just before its bracket).
  static Object? json(String pattern, String html) {
    for (final found in ranges(pattern, html)) {
      var index = found.end;
      while (index < html.length && html[index].trim().isEmpty) {
        index++;
      }
      if (index >= html.length || (html[index] != '{' && html[index] != '[')) continue;
      final text = balanced(html, index);
      if (text == null) continue;
      try {
        return jsonDecode(text);
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  /// The website writes the same yes/no as "true", true or 1 in different places.
  static bool flag(Object? value) => switch (value) {
    final String text => const ['true', '1', 'yes'].contains(text.toLowerCase()),
    final bool truth => truth,
    final num number => number != 0,
    _ => false,
  };

  static int? integer(Object? value) => switch (value) {
    final String text => int.tryParse(text.trim()) ?? double.tryParse(text)?.truncate(),
    final num number => number.isFinite ? number.truncate() : null,
    final bool truth => truth ? 1 : 0,
    _ => null,
  };

  static String? string(Object? value) => switch (value) {
    final String text => text.isEmpty ? null : text,
    final int number => '$number',
    final double number => number == number.truncateToDouble() && number.isFinite ? '${number.truncate()}' : '$number',
    final bool truth => truth ? '1' : '0',
    _ => null,
  };

  /// An address from a page, made whole against the website's own.
  static String? link(String? raw, String base) {
    final text = raw?.trim();
    if (text == null || text.isEmpty || text.startsWith('data:')) return null;
    if (text.startsWith('//')) return Uri.tryParse('https:$text')?.toString();
    if (text.startsWith('/')) return Uri.tryParse(base)?.resolve(text).toString();
    final url = Uri.tryParse(text);
    if (url == null || !url.scheme.startsWith('http')) return null;
    return text;
  }

  /// A preview clip, kept only when it is a kind the system player plays (some are webm).
  static String? clip(String? text, String base) {
    final url = link(text, base);
    if (url == null) return null;
    final path = Uri.tryParse(url)?.path ?? '';
    final dot = path.lastIndexOf('.');
    final extension = dot < 0 ? '' : path.substring(dot + 1).toLowerCase();
    return const ['mp4', 'm4v'].contains(extension) ? url : null;
  }

  static const _unreserved = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~';

  /// Percent-escapes one piece of an address. In a query spaces become "+", so a real "+" is escaped.
  static String escaped(String text, {required bool path}) {
    final result = StringBuffer();
    for (final byte in utf8.encode(text)) {
      final character = String.fromCharCode(byte);
      if (byte < 0x80 && _unreserved.contains(character)) {
        result.write(character);
      } else if (!path && byte == 0x20) {
        result.write('+');
      } else {
        result.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return result.toString();
  }

  /// An address on the website: a path already escaped, and query pairs escaped here.
  static String address(String base, String path, [List<(String, String)> query = const []]) {
    final home = Uri.tryParse(base);
    final origin = home == null || home.host.isEmpty ? base.replaceAll(RegExp(r'/+$'), '') : '${home.scheme}://${home.authority}';
    final pairs = [for (final (name, value) in query) '${escaped(name, path: false)}=${escaped(value, path: false)}'].join('&');
    return '$origin$path${pairs.isEmpty ? '' : '?$pairs'}';
  }

  /// "PT00H20M38S" → 1238.
  static int? isoDuration(String text) {
    final m = matches(r'^P(?:([0-9]+)D)?T?(?:([0-9]+)H)?(?:([0-9]+)M)?(?:([0-9]+)S)?$', text.trim()).firstOrNull;
    if (m == null) return null;
    int part(String value) => int.tryParse(value) ?? 0;
    final total = ((part(m[1]) * 24 + part(m[2])) * 60 + part(m[3])) * 60 + part(m[4]);
    return total > 0 ? total : null;
  }

  static DateTime? date(String text) {
    final whole = DateTime.tryParse(text.trim());
    if (whole != null) return whole;
    return text.length >= 10 ? DateTime.tryParse(text.substring(0, 10)) : null;
  }

  /// 1_675_424 → "1.7M", the way the websites write counts on their cards.
  static String short(int value) {
    String trimmed(double number) => number >= 100 ? '${number.round()}' : number.toStringAsFixed(1).replaceAll('.0', '');
    if (value >= 1000000000) return '${trimmed(value / 1000000000)}B';
    if (value >= 1000000) return '${trimmed(value / 1000000)}M';
    if (value >= 1000) return '${trimmed(value / 1000)}K';
    return '$value';
  }

  /// "19 hours ago"-style text for a moment, as the cards of the scripted kind of website write it.
  /// Written in English, as those cards are; iOS words it in the system's language.
  static String ago(DateTime date, {DateTime? now}) {
    final seconds = (now ?? DateTime.now()).difference(date).inSeconds;
    if (seconds < 60) return seconds <= 1 ? 'now' : '$seconds seconds ago';
    final units = [
      (60 * 60 * 24 * 365, 'year'),
      (60 * 60 * 24 * 30, 'month'),
      (60 * 60 * 24 * 7, 'week'),
      (60 * 60 * 24, 'day'),
      (60 * 60, 'hour'),
      (60, 'minute'),
    ];
    for (final (size, name) in units) {
      final count = seconds ~/ size;
      if (count >= 1) return '$count $name${count == 1 ? '' : 's'} ago';
    }
    return 'now';
  }
}

/// One variant of an HLS master playlist.
class VideoHLSVariant {
  const VideoHLSVariant({required this.url, required this.height, required this.width, required this.bandwidth});
  final String url;
  final int height;
  final int width;
  final int bandwidth;

  @override
  bool operator ==(Object other) =>
      other is VideoHLSVariant && other.url == url && other.height == height && other.width == width && other.bandwidth == bandwidth;
  @override
  int get hashCode => Object.hash(url, height, width, bandwidth);
}

/// An HLS address list (`VideoHLS` in `VideoMarkup.swift`): the master playlist's variants, by picture height.
abstract final class VideoHLS {
  /// Whether a playlist is a master (it lists variants) rather than a list of segments.
  static bool isMaster(String text) => text.contains('#EXT-X-STREAM-INF');

  static String resolve(String base, String line) => Uri.parse(base).resolve(line.trim()).toString();

  /// The variants a master playlist lists, tallest first. A variant without a size is named by its
  /// `NAME` ("480p") or its address ("480p.h264.mp4.m3u8").
  static List<VideoHLSVariant> variants(String text, String base) {
    final result = <VideoHLSVariant>[];
    final lines = text.split(RegExp(r'\r?\n|\r')).map((line) => line.trim()).toList();
    var index = 0;
    while (index < lines.length) {
      final line = lines[index];
      index++;
      if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
      final info = line.substring('#EXT-X-STREAM-INF:'.length);
      while (index < lines.length && (lines[index].isEmpty || lines[index].startsWith('#'))) {
        index++;
      }
      if (index >= lines.length) continue;
      final String url;
      try {
        url = resolve(base, lines[index]);
      } on FormatException {
        index++;
        continue;
      }
      index++;
      var height = 0, width = 0;
      final size = VideoMarkup.first('RESOLUTION=([0-9]+x[0-9]+)', info);
      if (size != null) {
        final parts = size.toLowerCase().split('x').map(int.tryParse).whereType<int>().toList();
        if (parts.length == 2) (width, height) = (parts[0], parts[1]);
      }
      if (height == 0) {
        final named = VideoMarkup.first(r'NAME="?([0-9]{3,4})p', info) ?? VideoMarkup.first(r'(?:^|[/_.-])([0-9]{3,4})p[._-]', Uri.parse(url).path);
        height = int.tryParse(named ?? '') ?? 0;
      }
      final bandwidth = int.tryParse(VideoMarkup.first(r'(?:^|,)BANDWIDTH=([0-9]+)', info) ?? '') ?? 0;
      if (!result.any((variant) => variant.url == url)) result.add(VideoHLSVariant(url: url, height: height, width: width, bandwidth: bandwidth));
    }
    result.sort((a, b) => a.height != b.height ? b.height.compareTo(a.height) : b.bandwidth.compareTo(a.bandwidth));
    return result;
  }

  /// Opens a detail's master playlists into one stream per height; a master that cannot be read stays as it is.
  static Future<VideoDetail> expand(VideoDetail detail, Future<String> Function(String url) read) async {
    final streams = <VideoStream>[];
    for (final stream in detail.streams) {
      if (stream.kind != VideoStreamKind.hls || stream.height != 0) {
        streams.add(stream);
        continue;
      }
      String text;
      try {
        text = await read(stream.url);
      } on Object {
        streams.add(stream);
        continue;
      }
      if (!isMaster(text)) {
        streams.add(stream);
        continue;
      }
      final found = variants(text, stream.url).where((variant) => variant.height > 0).toList();
      if (found.isEmpty) {
        streams.add(stream);
        continue;
      }
      for (final variant in found) {
        if (streams.any((other) => other.kind == VideoStreamKind.hls && other.height == variant.height)) continue;
        streams.add(VideoStream(kind: VideoStreamKind.hls, height: variant.height, width: variant.width, url: variant.url));
      }
    }
    int rank(VideoStream stream) => stream.kind == VideoStreamKind.hls ? 1 : 0;
    streams.sort((a, b) => rank(a) != rank(b) ? rank(b).compareTo(rank(a)) : b.height.compareTo(a.height));
    detail.streams = streams;
    return detail;
  }
}
