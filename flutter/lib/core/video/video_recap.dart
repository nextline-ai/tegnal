import 'dart:convert';
import 'dart:math' as math;

import '../taste/taste_models.dart';
import '../taste/taste_recap.dart';
import 'video_models.dart';
import 'video_store.dart';

/// `VideoRecapIndex`: video mode's recap issues, built from its own library: what was saved, and
/// what was watched and how far. The same magazine as the other modes, with the pages a video
/// library can fill. Pure and deterministic: tests feed it saved videos and history.
class VideoRecapIndex {
  VideoRecapIndex({required this.saved, required this.history, required this.timeZone}) : calendar = TasteCalendar(timeZone) {
    for (final watch in history) {
      items[key(watch.item)] = watch.item;
    }
    for (final kept in saved) {
      items[key(kept.item)] = kept.item;
    }
  }

  static const source = 'video';
  final List<VideoSaved> saved;
  final List<VideoWatch> history;
  final String timeZone;
  final TasteCalendar calendar;

  /// The library's videos by recap key, for pictures and for playing them from the story.
  final items = <String, VideoItem>{};

  /// A stable number for a video, so its recap key is the same on every launch (FNV-1a, as native).
  static int number(VideoItem item) {
    var hash = 1469598103934665603;
    for (final byte in utf8.encode(item.id)) {
      hash = (hash ^ byte) * 1099511628211;
    }
    return hash & 0x7FFFFFFFFFFFFFFF;
  }

  static String key(VideoItem item) => taste(item).key;
  static TasteItem taste(VideoItem item) => TasteItem(source: source, id: number(item), tags: const []);

  TasteRecap? recap({required TastePeriod period, required int offset, DateTime? now}) {
    final clock = now ?? DateTime.now();
    final interval = period.interval(offset: offset, now: clock, timeZone: timeZone);
    final previous = period.interval(offset: offset - 1, now: clock, timeZone: timeZone);
    if (interval == null || previous == null) return null;
    final result = TasteRecap(
      mode: TasteMode.comics,
      period: period,
      offset: offset,
      interval: interval,
      isComplete: !clock.isBefore(interval.end),
      isVideo: true,
    );
    final kept = saved.where((entry) => interval.contains(entry.savedAt)).toList()..sort((a, b) => b.savedAt.compareTo(a.savedAt));
    final watched = history.where((entry) => interval.contains(entry.watchedAt)).toList();
    double watchedSeconds(VideoWatch watch) => math.min(watch.position, watch.duration);
    result
      ..saves = kept.length
      ..previousSaves = saved.where((entry) => previous.contains(entry.savedAt)).length
      ..opens = watched.length
      ..previousOpens = history.where((entry) => previous.contains(entry.watchedAt)).length
      ..seconds = watched.fold(0.0, (sum, watch) => sum + watchedSeconds(watch))
      ..finished = watched.where((watch) => watch.finished).length;

    final days = <DateTime, RecapDay>{}, touched = <DateTime, Set<String>>{};
    void note(double at, VideoItem item, {required bool saved}) {
      final moment = calendar.fromSeconds(at), day = calendar.startOfDay(moment);
      (touched[day] ??= {}).add(item.id);
      if (saved) (days[day] ??= RecapDay(day)).saved += 1;
      result.hours[calendar.hour(moment)] += 1;
    }

    for (final entry in kept) {
      note(entry.savedAt, entry.item, saved: true);
    }
    for (final entry in watched) {
      note(entry.watchedAt, entry.item, saved: false);
    }
    for (final MapEntry(key: day, value: ids) in touched.entries) {
      (days[day] ??= RecapDay(day)).touched = ids.length;
    }
    final filled = <RecapDay>[];
    for (var day = interval.start; day.isBefore(interval.end); day = calendar.addDays(day, 1)) {
      filled.add(days[day] ?? RecapDay(day));
    }
    result
      ..days = filled
      ..activeDays = days.length;
    var best = 0, run = 0;
    for (final day in filled) {
      run = day.touched > 0 ? run + 1 : 0;
      best = math.max(best, run);
    }
    result.longestStreak = best;

    final seconds = <String, double>{};
    for (final watch in watched) {
      seconds[watch.item.id] = math.max(seconds[watch.item.id] ?? 0, watchedSeconds(watch));
    }
    result.saved = [
      for (final entry in kept)
        RecapWork(
          item: taste(entry.item),
          info: RecapWorkInfo(
            title: entry.item.title,
            artists: [?entry.item.uploader?.name],
            savedAt: DateTime.fromMicrosecondsSinceEpoch((entry.savedAt * 1e6).round(), isUtc: true),
          ),
          opens: seconds[entry.item.id] == null ? 0 : 1,
          seconds: seconds[entry.item.id] ?? 0,
        ),
    ];

    // The channel or performer behind the most videos saved or watched.
    final byPerson = <String, (VideoPerson, Set<String>, List<String>)>{};
    for (final entry in kept) {
      final person = entry.item.uploader;
      if (person == null) continue;
      final value = byPerson[person.id] ??= (person, <String>{}, <String>[]);
      value.$2.add(entry.item.id);
      value.$3.add(key(entry.item));
    }
    for (final entry in watched) {
      final person = entry.item.uploader;
      if (person == null) continue;
      (byPerson[person.id] ??= (person, <String>{}, <String>[])).$2.add(entry.item.id);
    }
    final ranked = byPerson.values.toList()..sort((a, b) => a.$2.length == b.$2.length ? a.$1.name.compareTo(b.$1.name) : b.$2.length.compareTo(a.$2.length));
    result.people = [for (final value in ranked.take(5)) RecapPerson(name: value.$1.name, role: RecapRole.channel, count: value.$2.length, works: value.$3)];

    result.persona = RecapIndex.persona(result, now: clock, calendar: calendar);
    return result;
  }

  /// Every month with activity, newest first, numbered like a magazine's run.
  List<TasteRecap> issues({TastePeriod period = TastePeriod.month, DateTime? now, int limit = 36}) {
    final clock = now ?? DateTime.now();
    final moments = [...saved.map((entry) => entry.savedAt), ...history.map((entry) => entry.watchedAt)];
    if (moments.isEmpty) return [];
    final first = calendar.fromSeconds(moments.reduce(math.min)), current = calendar.local(clock);
    final span = switch (period) {
      TastePeriod.week => calendar.week(clock).start.difference(calendar.week(first).start).inDays ~/ 7,
      TastePeriod.year => current.year - first.year,
      _ => (current.year - first.year) * 12 + current.month - first.month,
    };
    final result = <TasteRecap>[];
    for (var offset = 0; offset >= -math.max(0, span); offset--) {
      if (result.length >= limit) break;
      final recap = this.recap(period: period, offset: offset, now: clock);
      if (recap != null && recap.hasActivity) result.add(recap);
    }
    for (final (index, recap) in result.indexed) {
      recap.issue = result.length - index;
    }
    return result;
  }
}

/// `VideoStore.saved`/`history` read for the chosen website, as the native recap reads them.
extension VideoStoreRecap on VideoStore {
  /// A video kept only in Downloads is not a save.
  VideoRecapIndex recapIndex(String timeZone) =>
      VideoRecapIndex(saved: [for (final entry in saved) if (entry.folderID != VideoFolder.downloadsID) entry], history: history, timeZone: timeZone);
}
