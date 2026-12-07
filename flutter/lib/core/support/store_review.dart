import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'app_platform.dart';
import 'preferences.dart';

/// `StoreReviewPolicy`: when TEGNAL may ask for a Google Play rating. Only Play's own in-app review is used (asking
/// "do you like it?" first is against Play's rules), and only after something went well, once the person has come
/// back on a few days. Ported from `StoreReview.swift`.
class StoreReviewPolicy {
  StoreReviewPolicy({this.firstUse, this.activeDays = 0, this.lastDay, this.successes = 0, this.lastAsked, this.askedBuild});

  /// Days the app was opened on, counted once a day.
  static const minimumDays = 3;

  /// Time since the first use, so a new person is never asked in their first days.
  static const minimumAge = Duration(days: 4);

  /// Works read to the end, lessons and lab episodes finished since the last ask.
  static const minimumSuccesses = 3;

  /// Play limits its own prompt as well; TEGNAL asks far less.
  static const spacing = Duration(days: 120);

  DateTime? firstUse;
  int activeDays;
  String? lastDay;
  int successes;
  DateTime? lastAsked;
  int? askedBuild;

  bool shouldAsk({required DateTime now, required int build}) {
    final first = firstUse;
    if (first == null || now.difference(first) < minimumAge) return false;
    if (activeDays < minimumDays || successes < minimumSuccesses || askedBuild == build) return false;
    final asked = lastAsked;
    return asked == null || now.difference(asked) >= spacing;
  }

  /// Counts the day once and remembers the first use.
  void opened(DateTime date) {
    firstUse ??= date;
    final day = '${date.year}-${date.month}-${date.day}';
    if (day != lastDay) {
      lastDay = day;
      activeDays++;
    }
  }

  void asked(DateTime date, int build) {
    lastAsked = date;
    askedBuild = build;
    successes = 0;
  }

  Map<String, Object?> toJson() => {
    if (firstUse != null) 'firstUse': firstUse!.millisecondsSinceEpoch,
    'activeDays': activeDays,
    if (lastDay != null) 'lastDay': lastDay,
    'successes': successes,
    if (lastAsked != null) 'lastAsked': lastAsked!.millisecondsSinceEpoch,
    if (askedBuild != null) 'askedBuild': askedBuild,
  };

  static StoreReviewPolicy fromJson(Map<String, Object?> json) {
    DateTime? date(String key) => json[key] is int ? DateTime.fromMillisecondsSinceEpoch(json[key] as int) : null;
    return StoreReviewPolicy(
      firstUse: date('firstUse'),
      activeDays: json['activeDays'] is int ? json['activeDays'] as int : 0,
      lastDay: json['lastDay'] as String?,
      successes: json['successes'] is int ? json['successes'] as int : 0,
      lastAsked: date('lastAsked'),
      askedBuild: json['askedBuild'] as int?,
    );
  }
}

/// `StoreReview`: holds the rating policy's counts and asks at a quiet moment. Never while a work, an image, a lesson
/// or a lab episode is on screen, only a moment after the last of them closes, and only when something went well in
/// this session.
class StoreReview {
  StoreReview({Preferences? preferences, this.build = 0, DateTime Function()? now, Future<void> Function()? request})
    // ignore: prefer_initializing_formals
    : _preferences = preferences,
      _now = now ?? DateTime.now,
      request = request ?? _playReview {
    _load();
  }

  static const key = 'review.policy';
  static final StoreReview shared = StoreReview();
  static const _channel = MethodChannel('work.nextline.tegnal/screen');

  /// Fixture and test runs never see Play's prompt.
  static const _fixture = String.fromEnvironment('TEGNAL_FIXTURE');

  Preferences? _preferences;

  /// The installed build number (Android's `versionCode`), set when the app starts.
  int build;
  final DateTime Function() _now;

  /// Asks Play for its prompt. Replaced in tests.
  Future<void> Function() request;

  /// How long after the last play screen closes before asking, so the screen has settled.
  Duration delay = const Duration(milliseconds: 1500);

  StoreReviewPolicy policy = StoreReviewPolicy();

  /// The play screens on screen now, one token each.
  final Set<Object> playing = {};

  /// Successes counted in this session, so one work read twice counts once.
  final Set<String> _counted = {};

  /// Something went well in this session and the person has not been asked since.
  bool pending = false;
  Timer? _waiting;

  /// Set when the app starts: where the counts are kept.
  void attach(Preferences preferences, {required int build}) {
    _preferences = preferences;
    this.build = build;
    _load();
  }

  /// The app came to the front.
  void opened() {
    policy.opened(_now());
    _save();
  }

  /// Something went well: a work read to its last page, a lesson or a lab episode finished.
  void success(String id) {
    if (!_counted.add(id)) return;
    policy.successes++;
    pending = true;
    _save();
  }

  /// A play screen appeared (`true`) or went away (`false`).
  void play(Object token, bool visible) {
    if (visible) {
      playing.add(token);
      _waiting?.cancel();
      _waiting = null;
      return;
    }
    playing.remove(token);
    // Waits only when the moment could come: most closings start nothing.
    if (playing.isNotEmpty || !pending || !policy.shouldAsk(now: _now(), build: build)) return;
    _waiting?.cancel();
    _waiting = Timer(delay, askIfDue);
  }

  /// Asks when nothing is being played and the policy allows it.
  void askIfDue() {
    _waiting = null;
    if (playing.isNotEmpty || !pending || !policy.shouldAsk(now: _now(), build: build)) return;
    pending = false;
    policy.asked(_now(), build);
    _save();
    unawaited(request());
  }

  static Future<void> _playReview() async {
    if (_fixture.isNotEmpty || Platform.environment.containsKey('FLUTTER_TEST') || !AppPlatform.hasStoreReview) return;
    try {
      await _channel.invokeMethod<bool>('requestReview');
    } on Object {
      // Play is missing, or the app was not installed from it: nothing to show.
    }
  }

  void _load() {
    final stored = _preferences?.string(key);
    if (stored == null) return;
    try {
      policy = StoreReviewPolicy.fromJson((jsonDecode(stored) as Map).cast<String, Object?>());
    } on Object {
      policy = StoreReviewPolicy();
    }
  }

  void _save() => _preferences?.set(key, jsonEncode(policy.toJson()));
}

/// Marks a screen where a person reads, views or plays: the rating prompt never comes while one is open.
class StoreReviewPlay extends StatefulWidget {
  const StoreReviewPlay({super.key, required this.child, this.review});
  final Widget child;
  final StoreReview? review;

  @override
  State<StoreReviewPlay> createState() => _StoreReviewPlayState();
}

class _StoreReviewPlayState extends State<StoreReviewPlay> {
  final _token = Object();
  StoreReview get _review => widget.review ?? StoreReview.shared;

  @override
  void initState() {
    super.initState();
    _review.play(_token, true);
  }

  @override
  void dispose() {
    _review.play(_token, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
