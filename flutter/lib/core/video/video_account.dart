import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../content/site_account.dart' show SecretStore;

/// One cookie a browser holds, as much of it as deciding whether to keep it needs.
class VideoCookie {
  const VideoCookie({required this.name, required this.value, required this.domain, this.expires});
  final String name;
  final String value;
  final String domain;
  final DateTime? expires;
}

/// The website account video mode is signed in with (`VideoAccount.swift`): the cookies the website's own
/// sign-in page set, kept in the device's secure storage and sent with every page request. The app never
/// sees the password; it is typed into the website's page.
abstract final class VideoAccount {
  static const _key = 'video.account.tubesite';

  /// The device's secure storage, set at launch; tests and fixture runs keep the sign-in in memory.
  static SecretStore? store;
  static Map<String, String>? _cached;

  /// Counts sign-ins and sign-outs, so Settings and the website client follow them.
  static final changes = ValueNotifier<int>(0);

  static Map<String, String> get cookies {
    final cached = _cached;
    if (cached != null) return cached;
    var value = <String, String>{};
    final raw = store?.read(_key);
    if (raw != null) {
      try {
        value = {for (final MapEntry(:key, :value) in (jsonDecode(raw) as Map).entries) '$key': '$value'};
      } on Object {
        value = {};
      }
    }
    return _cached = value;
  }

  static bool get isSignedIn => cookies.isNotEmpty;

  /// The website's cookies among everything a browser holds: its own domain only, nothing that has run out.
  static Map<String, String> usable(List<VideoCookie> all, {DateTime? now}) {
    final time = now ?? DateTime.now();
    final result = <String, String>{};
    for (final cookie in all) {
      var domain = cookie.domain.toLowerCase();
      while (domain.startsWith('.')) {
        domain = domain.substring(1);
      }
      while (domain.endsWith('.')) {
        domain = domain.substring(0, domain.length - 1);
      }
      final expires = cookie.expires;
      if (!(domain == 'tubesite.com' || domain.endsWith('.tubesite.com')) ||
          cookie.value.isEmpty ||
          cookie.value == 'deleted' ||
          cookie.name.length > 100 ||
          cookie.value.length > 4096 ||
          (expires != null && !expires.isAfter(time))) {
        continue;
      }
      result[cookie.name] = cookie.value;
    }
    return result;
  }

  /// The cookies of an Android web view's `Cookie` header for the website's own address: the system
  /// gives only that site's cookies that have not run out.
  static List<VideoCookie> fromHeader(String? header, {String domain = 'www.tubesite.com'}) => [
    for (final part in (header ?? '').split(';'))
      if (part.indexOf('=') case final equals when equals > 0)
        VideoCookie(name: part.substring(0, equals).trim(), value: part.substring(equals + 1).trim(), domain: domain),
  ];

  /// Keeps a sign-in; false when the browser held nothing of the website's.
  static bool signIn(List<VideoCookie> all) {
    final value = usable(all);
    if (value.isEmpty) return false;
    _store(value);
    return true;
  }

  static void signOut() => _store(const {});

  static void _store(Map<String, String> value) {
    _cached = Map.of(value);
    store?.write(_key, value.isEmpty ? null : jsonEncode(value));
    changes.value++;
  }

  /// For tests: forgets what was read.
  @visibleForTesting
  static void reset({SecretStore? to}) {
    store = to;
    _cached = null;
  }
}
