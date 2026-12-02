import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../booru/booru_models.dart' show BooruServer;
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
  static const _knownVideo = {'f451a0ce975dbd22a62bd8204a25038ba485ac621a6f2fe2c605d7f3025c7a29'};

  /// `comics`, `video`, or null for a host known to be neither.
  static String? known(String? host) {
    final digest = _digest(host);
    if (digest == null) return null;
    if (_knownComics.containsKey(digest)) return 'comics';
    if (_knownVideo.contains(digest)) return 'video';
    return null;
  }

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
