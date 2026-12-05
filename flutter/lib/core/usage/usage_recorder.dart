import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../content/manga_urls.dart';
import '../support/preferences.dart';
import '../support/privacy_settings.dart';
import 'usage_ledger.dart';

/// `UsageRecorder`: keeps the Usage page's record: time on screen by area, and counts from the
/// places that already notice a page turn, a save or a search. Nothing is recorded while Incognito
/// Mode is on. The record is one preferences value (`usage.ledger`), so it is in every backup with
/// the rest of the settings and stays out of Drive sync; nothing of it is ever sent anywhere.
class UsageRecorder extends ChangeNotifier {
  UsageRecorder({Preferences? preferences, bool Function()? isIncognito, DateTime Function()? now, this.enabled = true})
    // ignore: prefer_initializing_formals
    : _preferences = preferences,
      _isIncognito = isIncognito ?? (() => PrivacySettings.isIncognito),
      _now = now ?? DateTime.now {
    ledger = load(this.preferences);
  }

  /// The app's recorder. Until launch installs one on the loaded preferences it records nothing, so
  /// tests and previews that open a reader leave no record and no timer behind.
  static UsageRecorder shared = UsageRecorder(enabled: false);

  /// False for the stand-in before launch: nothing is counted and nothing is written.
  final bool enabled;

  static const key = 'usage.ledger';

  /// Time is written down at least this often while the app is on screen, so a crash loses little.
  static const checkpointInterval = Duration(seconds: 60);

  /// Counts wait this long before they are written, so a page turn does not rewrite the record each time.
  static const saveDelay = Duration(seconds: 10);

  final Preferences? _preferences;
  final bool Function() _isIncognito;
  final DateTime Function() _now;
  late UsageLedger ledger;
  UsageArea? _area;
  DateTime? _spanStart;
  Timer? _saveTimer;
  Timer? _ticker;

  Preferences get preferences => _preferences ?? ContentPreferences.defaults;
  UsageArea? get area => _area;
  UsageDay get today => UsageDay.of(_now());

  static UsageLedger load(Preferences preferences) {
    final text = preferences.string(key);
    if (text == null) return UsageLedger();
    try {
      final json = jsonDecode(text);
      return json is Map<String, Object?> ? UsageLedger.fromJson(json) : UsageLedger();
    } catch (_) {
      return UsageLedger();
    }
  }

  // Time

  /// The app came to the front or left it. Leaving writes the record at once.
  void setForeground(bool active) {
    if (!enabled) return;
    checkpoint();
    if (active) {
      _spanStart ??= _now();
      _ticker ??= Timer.periodic(checkpointInterval, (_) => checkpoint());
    } else {
      _spanStart = null;
      _ticker?.cancel();
      _ticker = null;
      save();
    }
  }

  /// The part of the app on screen: an area, or null for the home scene.
  void setArea(UsageArea? next) {
    if (next == _area) return;
    checkpoint();
    _area = next;
  }

  /// Writes down the time since the last checkpoint, for the area on screen. Time in Incognito Mode is dropped.
  void checkpoint() {
    final start = _spanStart;
    if (start == null) return;
    final end = _now();
    _spanStart = end;
    if (!end.isAfter(start) || _isIncognito()) return;
    ledger.addTime(_area, start, end);
    _changed();
  }

  // Counts

  /// Adds to a count for today. Ignored in Incognito Mode.
  void add(UsageKind kind, UsageArea? area, [double amount = 1]) {
    if (!enabled || !(amount > 0) || _isIncognito()) return;
    ledger.addKind(kind, area, amount, today);
    _changed();
  }

  /// A comics reading that has ended (`TasteViewingSession.finish`): one work, the pages looked
  /// at, its time, and whether it reached the last page.
  void read({required double seconds, required int pages, required bool finished, UsageArea area = UsageArea.comics}) {
    add(UsageKind.opened, area);
    add(UsageKind.pages, area, pages.toDouble());
    if (finished) add(UsageKind.finished, area);
    add(UsageKind.viewing, area, seconds);
  }

  // Storage

  void _changed() {
    notifyListeners();
    _saveTimer ??= Timer(saveDelay, save);
  }

  void save() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final text = jsonEncode(ledger.toJson());
    if (preferences.string(key) != text) preferences.set(key, text);
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _ticker?.cancel();
    super.dispose();
  }
}
