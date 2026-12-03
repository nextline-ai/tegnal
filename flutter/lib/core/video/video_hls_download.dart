import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import '../content/content_errors.dart';
import '../content/content_transport.dart' show HttpReply;
import '../support/web_client.dart';
import 'video_markup.dart';
import 'video_models.dart';

/// One piece of a media playlist, with what it needs to be read: its byte range, its key and its
/// init section.
class HLSSegment {
  const HLSSegment({required this.url, required this.duration, this.range, this.key, this.map});
  final String url;
  final double duration;

  /// Bytes `start` to `start + length - 1` of the address, when the playlist names a range.
  final ({int start, int length})? range;
  final HLSKey? key;
  final HLSMap? map;
}

/// `#EXT-X-KEY` with `METHOD=AES-128`: the key's address and its IV (the segment's sequence number when none is named).
class HLSKey {
  const HLSKey({required this.url, this.iv});
  final String url;
  final Uint8List? iv;
}

/// `#EXT-X-MAP`: the init section fMP4 segments are read with.
class HLSMap {
  const HLSMap({required this.url, this.range});
  final String url;
  final ({int start, int length})? range;

  @override
  bool operator ==(Object other) => other is HLSMap && other.url == url && other.range == range;
  @override
  int get hashCode => Object.hash(url, range);
}

/// A media playlist: its segments, in order, from the first sequence number.
class HLSMediaPlaylist {
  const HLSMediaPlaylist({required this.segments, required this.firstSequence});
  final List<HLSSegment> segments;
  final int firstSequence;

  /// fMP4 segments come with an init section; transport-stream segments without.
  bool get isFragmentedMP4 => segments.any((segment) => segment.map != null);
  double get duration => segments.fold(0, (total, segment) => total + segment.duration);

  static ({int start, int length})? _range(String text, int next) {
    final parts = text.trim().replaceAll('"', '').split('@');
    final length = int.tryParse(parts.first);
    if (length == null) return null;
    final start = parts.length > 1 ? int.tryParse(parts[1]) ?? next : next;
    return (start: start, length: length);
  }

  static Map<String, String> attributes(String text) {
    final result = <String, String>{};
    for (final m in VideoMarkup.matches(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)', text)) {
      final value = m[2];
      result[m[1].toUpperCase()] = value.length >= 2 && value.startsWith('"') && value.endsWith('"') ? value.substring(1, value.length - 1) : value;
    }
    return result;
  }

  static Uint8List? _iv(String? text) {
    if (text == null) return null;
    var hex = text.trim();
    if (hex.startsWith('0x') || hex.startsWith('0X')) hex = hex.substring(2);
    if (hex.isEmpty || hex.length > 32) return null;
    hex = hex.padLeft(32, '0');
    final bytes = Uint8List(16);
    for (var index = 0; index < 16; index++) {
      final byte = int.tryParse(hex.substring(index * 2, index * 2 + 2), radix: 16);
      if (byte == null) return null;
      bytes[index] = byte;
    }
    return bytes;
  }

  /// Reads a media playlist. Throws [VideoError.unreadable] for a key method this reader cannot open
  /// (`SAMPLE-AES`), which only the system's own player could.
  static HLSMediaPlaylist parse(String text, String base) {
    final segments = <HLSSegment>[];
    var sequence = 0;
    double duration = 0;
    ({int start, int length})? range;
    var nextByte = 0;
    HLSKey? key;
    HLSMap? map;
    for (final raw in text.split(RegExp(r'\r?\n|\r'))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        sequence = int.tryParse(line.substring('#EXT-X-MEDIA-SEQUENCE:'.length).trim()) ?? 0;
      } else if (line.startsWith('#EXTINF:')) {
        duration = double.tryParse(line.substring('#EXTINF:'.length).split(',').first.trim()) ?? 0;
      } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
        range = _range(line.substring('#EXT-X-BYTERANGE:'.length), nextByte);
      } else if (line.startsWith('#EXT-X-KEY:')) {
        final found = attributes(line.substring('#EXT-X-KEY:'.length));
        final method = (found['METHOD'] ?? 'NONE').toUpperCase();
        if (method == 'NONE') {
          key = null;
        } else if (method == 'AES-128' && found['URI'] != null) {
          key = HLSKey(url: VideoHLS.resolve(base, found['URI']!), iv: _iv(found['IV']));
        } else {
          throw VideoError.unreadable;
        }
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final found = attributes(line.substring('#EXT-X-MAP:'.length));
        final uri = found['URI'];
        if (uri != null) map = HLSMap(url: VideoHLS.resolve(base, uri), range: found['BYTERANGE'] == null ? null : _range(found['BYTERANGE']!, 0));
      } else if (!line.startsWith('#')) {
        final url = VideoHLS.resolve(base, line);
        // A range without a start continues where the last one ended (parsed with `nextByte` above).
        final segmentRange = range;
        segments.add(HLSSegment(url: url, duration: duration, range: segmentRange, key: key, map: map));
        if (segmentRange != null) {
          nextByte = segmentRange.start + segmentRange.length;
        }
        duration = 0;
        range = null;
      }
    }
    return HLSMediaPlaylist(segments: segments, firstSequence: sequence);
  }
}

/// Reads one address and answers its reply; the downloader reads the body as it comes.
typedef VideoGet = Future<HttpReply> Function(Uri url, Map<String, String> headers);

/// What a kept stream became: its size and the kind of file (`ts` or `mp4`).
typedef VideoKeptStream = ({int bytes, String extension});

/// Cancels a download from outside: the segment being read stops and nothing more is asked.
class VideoDownloadCancel {
  bool _cancelled = false;
  void Function()? _abort;
  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    _abort?.call();
  }
}

/// Keeps an HLS stream on the device as one file the system player plays offline (`VideoStreamDownloader`
/// on iOS keeps a `.movpkg`; Android has no such package, so the pieces are joined): transport-stream
/// segments joined into one `.ts`, or the fMP4 init section followed by its fragments as one `.mp4`.
/// AES-128 segments are opened on the way with the playlist's key. The pieces are read one at a time over
/// one connection, each asked again at most twice when the network cut it, as a player reads them.
class VideoHLSDownloader {
  VideoHLSDownloader({VideoGet? get, this.retryDelay = const Duration(seconds: 1)}) : _get = get ?? _webGet;

  final VideoGet _get;

  /// The wait before a cut piece is asked again (doubled the second time); tests wait no time.
  final Duration retryDelay;

  static Future<HttpReply> _webGet(Uri url, Map<String, String> headers) => WebClient.open(url, headers: headers, layout: WebLayout.desktop);

  /// Keeps [playlist] (a master or a media playlist) at [stem] plus `.ts` or `.mp4`. A master gives its
  /// tallest variant no taller than [limit], or its smallest.
  Future<VideoKeptStream> download(
    String playlist,
    Map<String, String> headers, {
    required String stem,
    required int limit,
    required void Function(double progress) report,
    VideoDownloadCancel? cancel,
  }) async {
    final token = cancel ?? VideoDownloadCancel();
    var address = playlist;
    var text = utf8.decode(await _read(address, headers, token, dest: 'empty'), allowMalformed: true);
    if (VideoHLS.isMaster(text)) {
      final variants = VideoHLS.variants(text, address);
      final sized = variants.where((variant) => variant.height > 0).toList();
      final chosen = sized.where((variant) => limit <= 0 || variant.height <= limit).firstOrNull ?? sized.lastOrNull ?? variants.lastOrNull;
      if (chosen == null) throw VideoError.unreadable;
      address = chosen.url;
      text = utf8.decode(await _read(address, headers, token, dest: 'empty'), allowMalformed: true);
    }
    if (!text.trimLeft().startsWith('#EXTM3U')) throw VideoError.unreadable;
    final media = HLSMediaPlaylist.parse(text, address);
    if (media.segments.isEmpty) throw VideoError.unreadable;
    final extension = media.isFragmentedMP4 ? 'mp4' : 'ts';
    final destination = File('$stem.$extension');
    final partial = File('${destination.path}.part');
    final keys = <String, Uint8List>{};
    final total = media.duration > 0 ? media.duration : media.segments.length.toDouble();
    var done = 0.0;
    HLSMap? written;
    final sink = partial.openWrite();
    try {
      for (final (index, segment) in media.segments.indexed) {
        if (token.isCancelled) throw const VideoError(VideoErrorKind.http);
        // A stream that changes its init section mid-way (a new rendition) writes the new one before its fragments.
        final map = segment.map;
        if (map != null && map != written) {
          sink.add(await _read(map.url, headers, token, range: map.range));
          written = map;
        }
        var bytes = await _read(segment.url, headers, token, range: segment.range);
        final key = segment.key;
        if (key != null) {
          final secret = keys[key.url] ??= await _key(key.url, headers, token);
          bytes = decrypt(bytes, secret, key.iv ?? sequenceIV(media.firstSequence + index));
        }
        sink.add(bytes);
        done += media.duration > 0 ? segment.duration : 1;
        report((done / total).clamp(0, 1).toDouble());
      }
      await sink.flush();
      await sink.close();
      if (token.isCancelled) throw const VideoError(VideoErrorKind.http);
      if (destination.existsSync()) destination.deleteSync();
      await partial.rename(destination.path);
      return (bytes: destination.lengthSync(), extension: extension);
    } catch (_) {
      try {
        await sink.close();
      } on Object {
        // Already closed.
      }
      if (partial.existsSync()) partial.deleteSync();
      rethrow;
    }
  }

  Future<Uint8List> _key(String url, Map<String, String> headers, VideoDownloadCancel token) async {
    final bytes = await _read(url, headers, token, dest: 'empty');
    if (bytes.length != 16) throw VideoError.unreadable;
    return bytes;
  }

  /// One address read whole, asked again at most twice when the network cut it or the host was busy.
  Future<Uint8List> _read(String url, Map<String, String> headers, VideoDownloadCancel token, {({int start, int length})? range, String dest = 'video'}) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await _readOnce(url, headers, token, range: range, dest: dest);
      } on Object catch (error) {
        final transient = error is NetworkError && error.code != NetworkErrorCode.cancelled || error is _Busy || error is TimeoutException;
        if (token.isCancelled || !transient || attempt >= 2) {
          if (error is _Busy) throw VideoError(VideoErrorKind.http, error.status);
          rethrow;
        }
        await Future<void>.delayed(retryDelay * (attempt + 1));
      }
    }
  }

  Future<Uint8List> _readOnce(
    String url,
    Map<String, String> headers,
    VideoDownloadCancel token, {
    ({int start, int length})? range,
    required String dest,
  }) async {
    final reply = await _get(Uri.parse(url), {
      'Sec-Fetch-Dest': dest,
      ...headers,
      if (range != null) 'Range': 'bytes=${range.start}-${range.start + range.length - 1}',
    });
    token._abort = reply.abort;
    try {
      if (token.isCancelled) {
        reply.abort?.call();
        throw const VideoError(VideoErrorKind.http);
      }
      final status = reply.statusCode;
      if (status == 429 || (status >= 500 && status <= 504)) {
        reply.abort?.call();
        throw _Busy(status);
      }
      if (status < 200 || status >= 300) {
        reply.abort?.call();
        throw status == 403 || status == 410 ? VideoError.blocked : VideoError(VideoErrorKind.http, status);
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in reply.body) {
        builder.add(chunk);
        if (token.isCancelled) break;
      }
      if (token.isCancelled) throw const VideoError(VideoErrorKind.http);
      final length = int.tryParse(reply.headers.entries.where((entry) => entry.key.toLowerCase() == 'content-length').firstOrNull?.value.firstOrNull ?? '');
      final bytes = builder.takeBytes();
      // A body that ended early is a cut connection, not a piece.
      if (length != null && length > 0 && bytes.length < length) throw const NetworkError(NetworkErrorCode.networkConnectionLost);
      // A host that ignores the range sends the whole file: the named bytes are cut out of it.
      if (range != null && status == 200 && bytes.length > range.length && bytes.length >= range.start + range.length) {
        return Uint8List.sublistView(bytes, range.start, range.start + range.length);
      }
      return bytes;
    } finally {
      token._abort = null;
    }
  }

  /// The IV a segment without its own is read with: its sequence number as 16 bytes, big-endian.
  static Uint8List sequenceIV(int sequence) {
    final iv = Uint8List(16);
    var value = sequence;
    for (var index = 15; index >= 8 && value > 0; index--) {
      iv[index] = value & 0xFF;
      value >>= 8;
    }
    return iv;
  }

  /// AES-128 in CBC with PKCS#7 padding, as HLS writes it.
  static Uint8List decrypt(Uint8List data, Uint8List key, Uint8List iv) {
    if (data.isEmpty || data.length % 16 != 0) throw VideoError.unreadable;
    final cipher = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
      ..init(false, PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(ParametersWithIV(KeyParameter(key), iv), null));
    try {
      return cipher.process(data);
    } on ArgumentError {
      throw VideoError.unreadable;
    }
  }

  /// For tests: the same cipher the other way.
  static Uint8List encrypt(Uint8List data, Uint8List key, Uint8List iv) {
    final cipher = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
      ..init(true, PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(ParametersWithIV(KeyParameter(key), iv), null));
    return cipher.process(data);
  }
}

class _Busy implements Exception {
  const _Busy(this.status);
  final int status;
}
