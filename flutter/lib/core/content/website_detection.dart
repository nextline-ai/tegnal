import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../booru/booru_models.dart' show BooruServer;
import '../video/video_models.dart' show VideoEngine;
import 'manga_urls.dart';

/// What kind of website an address is, looked for past a browser check or a sign-in page. Ported from
/// `ServerType.detect` in the iOS app; both connection sheets (and their tests) share it.
abstract final class WebsiteDetection {
  /// Websites known beforehand, by the digest of their domain: these greet a first visitor with a check or
  /// a sign-in page, which says nothing about what is behind it. Digests, never names.
  static const _knownComics = {
    '18a79419bbf79acdbb5373ec92b740e97544190c818551fabb8cb8cbfa089be4': MangaBackend.indexed,
    '1b047e60dd887a4f010dc3ee0c3305b011d3ee6e40b8cd8d7a70c5fe74efc955': MangaBackend.keyed,
    '3eb2fe8d6f00dba0f737d0c6996400f0b2bd7b989f0d2922dadaaca1f3dddfe6': MangaBackend.keyed,
    '6d28064055636bffaf59e71045943debcd9daf018ac4d7a2b6479433d75af76a': MangaBackend.document,
    'f7421b694fd09a397504ec051a72405a9c582df17678d2371165d7c28ae3da82': MangaBackend.document,
    '9dddff112b8c038f94946205a1cafe99d0820e88192028ad751405fc107f8544': MangaBackend.paged,
  };
  static const _knownVideo = {
    'f451a0ce975dbd22a62bd8204a25038ba485ac621a6f2fe2c605d7f3025c7a29': VideoEngine.tube,
    'fa5a46404fb6405a5107dd41215b6531cbf0c156c3c8d09aef8460453d5101b9': VideoEngine.scripted,
    '91d6c40c6b45af31b73ab898e989b57d98885fd160622ef8c6ac07ecf05f933a': VideoEngine.scripted,
    '240da92e5f738b73a4bc617e1617e5b380b804d65ba0ba4772c9bf232a337166': VideoEngine.scripted,
    'cef4047af2dc900f3108b9981dd383b62c885bf18d29d7a9c173b7509a81595b': VideoEngine.scripted,
    '6eba6edf984bf767ab88553aed11872a8842cc576daee425e12fb16f6722ad06': VideoEngine.hydrated,
    '7150cb10cf043d85e7381b17d0bbac237aba804d792abd76c30229f7db0d4fb6': VideoEngine.hydrated,
    'ded954c9461dc3b29a570fca219187973b68f1a76d4f15dc4d6fa4eb7e88cab0': VideoEngine.hydrated,
    '4b828231e17ec514c2bda3ff9bab6a9aa8702bd0c8e974f71708507a386676ed': VideoEngine.hydrated,
    '02a847654295a66c76a18a34fac66089cb8ea27306cae80cdd5b3210fa75674c': VideoEngine.hydrated,
    'b41d32862854b90ed90dd9c613c3e8e884812cf2d6ab43b615b06208a1f92897': VideoEngine.hydrated,
    'b2c11c3654848f5350f071678c9ede9142621e1010f633958a9e61b61e71c9f2': VideoEngine.hydrated,
    '09d5f175da2e8baf366b34e8c21bd010df7078af74b969c7af43894e10c75e89': VideoEngine.hydrated,
    '0b383673b7150e88626ce18ba619bfe35e93440d15e10cee343269f4ca9d0322': VideoEngine.hydrated,
    'e63dd75bbec48ccdeffd1d10da70e9c82e3c9ab5da374827beaeec4435ad1d42': VideoEngine.hydrated,
    '446d98a86986f9b1199580b7bf942e85b50ab2f3c2b686cbffbc6ff953409acd': VideoEngine.hydrated,
  };

  /// `comics`, `video`, or null for a host known to be neither.
  static String? known(String? host) {
    final digest = _digest(host);
    if (digest == null) return null;
    if (_knownComics.containsKey(digest)) return 'comics';
    if (_knownVideo.containsKey(digest)) return 'video';
    return null;
  }

  /// The kind of a video website known beforehand, by the digest of its domain.
  static VideoEngine? knownVideoEngine(String? host) => _knownVideo[_digest(host)];

  /// The kind of a comics website known beforehand, by the digest of its domain.
  static MangaBackend? knownComicsKind(String? host) => _knownComics[_digest(host)];

  static String? _digest(String? host) {
    final labels = BooruServer.bareHost(host ?? '').split('.').where((label) => label.isNotEmpty).toList();
    if (labels.length < 2) return null;
    return sha256.convert(utf8.encode(labels.sublist(labels.length - 2).join('.'))).toString();
  }

  /// Which kind of comics website a page belongs to, by what it is made of.
  static MangaBackend? comicsKind(String html) {
    if (MangaUrls.isDocumentPage(html)) return MangaBackend.document;
    if (MangaUrls.isIndexedPage(html)) return MangaBackend.indexed;
    if (MangaUrls.isKeyedPage(html)) return MangaBackend.keyed;
    if (MangaUrls.isPagedPage(html)) return MangaBackend.paged;
    return null;
  }

  /// A page that stands in front of the website: a browser check, or a sign-in form. The website's own
  /// pages may come once the check passes, or at another address.
  static bool isGate(String html) {
    const checks = ['Just a moment', 'challenge-platform', 'cf-chl', 'cf_chl', 'Checking your browser', 'captcha', 'turnstile', 'leastFactor'];
    final lower = html.toLowerCase();
    if (checks.any((check) => lower.contains(check.toLowerCase()))) return true;
    if (RegExp(r'''<input[^>]+type=["']?password''', caseSensitive: false).hasMatch(html)) return true;
    // A page with next to nothing on it is a redirect or a shell still to be filled in.
    return html.length < 600;
  }

  /// Addresses that show a website's own lists even when its front page is a gate.
  static const probes = ['/video', '/categories'];

  /// In order: a website known beforehand; what the front page is made of; and, when the front page is a
  /// gate, the same page again once the check has had time to pass, then a few addresses that list a
  /// website's content directly. Each step is one request, [wait] apart. Throws when the front page could
  /// not be loaded at all.
  static Future<T?> detect<T>(
    Uri url, {
    required Future<String> Function(Uri url) load,
    required T? Function(String html) recognizing,
    required T? Function(String kind) knownAs,
    required T? Function(String html) probe,
    Duration wait = const Duration(seconds: 3),
  }) async {
    final kind = known(url.host);
    if (kind != null) {
      final type = knownAs(kind);
      if (type != null) return type;
    }
    var html = await load(url);
    final first = recognizing(html);
    if (first != null) return first;
    if (!isGate(html)) return null;
    // The app's browser keeps what a passed check gave it, so the page behind the gate may now show.
    for (var attempt = 0; attempt < 2; attempt++) {
      await Future<void>.delayed(wait);
      try {
        html = await load(url);
      } on Object {
        break;
      }
      final type = recognizing(html);
      if (type != null) return type;
      if (!isGate(html)) return null;
    }
    for (final path in probes) {
      final String page;
      try {
        page = await load(url.resolve(path));
      } on Object {
        continue;
      }
      final type = probe(page) ?? recognizing(page);
      if (type != null) return type;
      await Future<void>.delayed(wait);
    }
    return null;
  }
}
