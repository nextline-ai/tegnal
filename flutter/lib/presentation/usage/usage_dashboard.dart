import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/booru/booru_models.dart';
import '../../core/booru/booru_store.dart';
import '../../core/downloads/download_store.dart';
import '../../core/lab/lab_store.dart';
import '../../core/lab/learning_courses.dart';
import '../../core/lab/member_since.dart';
import '../../core/storage/app_database.dart';
import '../../core/support/l10n.dart';
import '../../core/support/privacy_settings.dart';
import '../../core/taste/taste_controller.dart';
import '../../core/taste/taste_models.dart';
import '../../core/taste/taste_recap.dart';
import '../../core/usage/usage_ledger.dart';
import '../../core/usage/usage_recorder.dart';
import '../../core/video/video_downloads.dart';
import '../../core/video/video_recap.dart';
import '../../core/video/video_store.dart';
import '../design/grouped_form.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';
import '../study_mode/study_kit.dart' show StudyIcon;
import '../taste/taste_context.dart';
import '../taste/taste_presentation.dart';
import '../design/layout_metrics.dart';

/// Where the Usage page reads what the libraries and learning mode already keep. Each part may be
/// missing (in tests), and then its figures show as zero.
class UsageSources {
  const UsageSources({this.database, this.images, this.taste, this.adultModesClosed = _open});

  factory UsageSources.of(TasteContext taste) => UsageSources(
    database: taste.booru.database,
    images: taste.booru.store,
    taste: taste.controller,
    adultModesClosed: () => taste.booru.adultModesClosed,
  );

  static bool _open() => false;

  /// The comics library.
  final AppDatabase? database;

  /// Image mode's library, which also holds 2D AI 배우기's records.
  final BooruStore? images;
  final TasteController? taste;

  /// Safe Mode closes Comics and Video Mode; their use is then left out of every figure.
  final bool Function() adultModesClosed;
}

/// Settings › Usage: the record of using TEGNAL, all time, at a glance. Built only from what this device keeps
/// (`UsageRecorder`, the libraries, learning mode's records and the Recap's own analysis); nothing is sent anywhere.
/// Ported from `UsageDashboard.swift`.
class UsageDashboard extends StatefulWidget {
  const UsageDashboard({super.key, required this.sources, this.recorder, this.badge});
  final UsageSources sources;

  /// The app's recorder unless a test gives one.
  final UsageRecorder? recorder;
  final MemberBadge? badge;

  @override
  State<UsageDashboard> createState() => _UsageDashboardState();
}

class _UsageDashboardState extends State<UsageDashboard> with WidgetsBindingObserver {
  UsageFacts _facts = UsageFacts();
  late final UsageRecorder _recorder = widget.recorder ?? UsageRecorder.shared;
  late final MemberBadge _badge = widget.badge ?? MemberBadge.shared;

  @override
  void initState() {
    super.initState();
    _recorder.addListener(_changed);
    _badge.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
    // The time still running is written down, so the page shows it.
    _recorder.checkpoint();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _recorder.removeListener(_changed);
    _badge.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _load() {
    if (!mounted) return;
    final facts = UsageFacts.load(widget.sources, hidden: widget.sources.adultModesClosed());
    if (mounted) setState(() => _facts = facts);
  }

  UsageSummary get _summary => UsageSummary(ledger: _recorder.ledger, today: _recorder.today, adultModesClosed: widget.sources.adultModesClosed());

  Color _secondary(BuildContext context) => TegnalColors.secondaryLabel.resolveFrom(context);
  Color _label(BuildContext context) => TegnalColors.label.resolveFrom(context);
  TextStyle _headline(BuildContext context) => TegnalType.style(17, weight: FontWeight.w600, color: _label(context));

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    return SettingsPage(
      key: const Key('usage.dashboard'),
      title: L10n.text('usage.title'),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: ReadableWidth.text.value),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final section in [
                    _overview(context, summary),
                    if (!summary.isEmpty) _weeklyTime(context, summary),
                    for (final area in summary.visible) _areaCard(context, area, summary),
                    _library(context, summary),
                    ?_highlights(context, summary),
                    _activity(context, summary),
                    _privacy(context, summary),
                  ]) ...[section, const SizedBox(height: 18)],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // Overview

  Widget _overview(BuildContext context, UsageSummary summary) {
    final since = _badge.since?.date;
    final large = TegnalType.style(34, weight: FontWeight.w700, color: _label(context));
    return UsageSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (since != null)
            MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    L10n.text('usage.withSince', [UsageFormat.date(DateTime.fromMillisecondsSinceEpoch((since * 1000).round()))]),
                    style: TegnalType.style(15, color: _secondary(context)),
                  ),
                  const SizedBox(height: 4),
                  Text(UsageFormat.days(MemberSince.days(since, DateTime.now().millisecondsSinceEpoch / 1000)), style: large),
                ],
              ),
            )
          else
            Text(L10n.text('usage.title'), style: large),
          const SizedBox(height: 16),
          Container(height: 0.5, color: TegnalColors.separator.resolveFrom(context)),
          const SizedBox(height: 16),
          if (summary.isEmpty)
            _label2(context, CupertinoIcons.clock, L10n.text('usage.empty'), 15)
          else ...[
            _grid([
              UsageMetric(title: 'usage.totalTime', value: UsageFormat.duration(summary.totalTime), icon: CupertinoIcons.clock),
              UsageMetric(title: 'usage.today', value: UsageFormat.duration(summary.todayTime), icon: CupertinoIcons.sun_max),
              UsageMetric(title: 'usage.daysUsed', value: UsageFormat.count(summary.activeDays), icon: CupertinoIcons.calendar),
              UsageMetric(title: 'usage.dailyAverage', value: UsageFormat.duration(summary.averagePerDay), icon: CupertinoIcons.chart_bar),
              UsageMetric(title: 'usage.streak', value: UsageFormat.days(summary.currentStreak), icon: CupertinoIcons.flame),
              UsageMetric(title: 'usage.longestStreak', value: UsageFormat.days(summary.longestStreak), icon: CupertinoIcons.rosette),
            ], spacing: 14),
            if (summary.since case final since?) ...[
              const SizedBox(height: 16),
              Text(L10n.text('usage.recordedSince', [UsageFormat.date(since.start)]), style: TegnalType.style(12, color: _secondary(context))),
            ],
          ],
        ],
      ),
    );
  }

  Widget _weeklyTime(BuildContext context, UsageSummary summary) => UsageSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(L10n.text('usage.weeklyTime'), style: _headline(context)),
        const SizedBox(height: 14),
        Semantics(
          label: L10n.text('usage.weeklyTime'),
          child: UsageWeekChart(weeks: summary.weeklyTime(), tint: TastePresentation.accent(context), height: 150, axes: true),
        ),
      ],
    ),
  );

  // Areas

  Widget _areaCard(BuildContext context, UsageArea area, UsageSummary summary) {
    final metrics = _metrics(area, summary);
    final tint = area.tint.resolveFrom(context);
    return UsageSurface(
      key: Key('usage.area.${area.name}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MergeSemantics(
            child: Row(
              children: [
                SettingsIconTile(tint: tint, glyph: area.glyph),
                const SizedBox(width: 10),
                Expanded(child: Text(area.title, style: _headline(context))),
                const SizedBox(width: 8),
                Text(
                  UsageFormat.duration(summary.value(UsageKind.time, area)),
                  style: _headline(context).copyWith(color: _secondary(context), fontFeatures: const [FontFeature.tabularFigures()]),
                ),
              ],
            ),
          ),
          if (metrics.isNotEmpty) ...[const SizedBox(height: 14), _grid(metrics, spacing: 12)],
          const SizedBox(height: 14),
          Semantics(
            label: L10n.text('usage.weeklyTimeOf', [area.title]),
            child: UsageWeekChart(weeks: summary.weekly(UsageKind.time, area), tint: tint, height: 56, axes: false),
          ),
        ],
      ),
    );
  }

  List<UsageMetric> _metrics(UsageArea area, UsageSummary summary) {
    String count(UsageKind kind) => UsageFormat.count(summary.value(kind, area).toInt());
    String time(UsageKind kind) => UsageFormat.duration(summary.value(kind, area));
    return switch (area) {
      UsageArea.comics => [
        UsageMetric(title: 'usage.worksRead', value: count(UsageKind.opened)),
        UsageMetric(title: 'usage.pagesRead', value: count(UsageKind.pages)),
        UsageMetric(title: 'usage.finished', value: count(UsageKind.finished)),
        UsageMetric(title: 'usage.readingTime', value: time(UsageKind.viewing)),
      ],
      UsageArea.image => [
        UsageMetric(title: 'usage.imagesViewed', value: count(UsageKind.opened)),
        UsageMetric(title: 'usage.viewingTime', value: time(UsageKind.viewing)),
      ],
      UsageArea.video => [
        UsageMetric(title: 'usage.videosPlayed', value: count(UsageKind.opened)),
        UsageMetric(title: 'usage.watchTime', value: time(UsageKind.viewing)),
      ],
      UsageArea.learning => [
        UsageMetric(title: 'usage.gemsEarned', value: UsageFormat.count(_facts.learning.gems)),
        UsageMetric(title: 'usage.cards', value: UsageFormat.count(_facts.learning.cards)),
        UsageMetric(title: 'usage.lessons', value: UsageFormat.count(_facts.learning.lessons)),
        UsageMetric(title: 'usage.answers', value: UsageFormat.count(_facts.learning.answers)),
        UsageMetric(title: 'usage.courses', value: UsageFormat.count(_facts.learning.courses)),
        UsageMetric(title: 'usage.flops', value: UsageFormat.count(_facts.learning.fails)),
      ],
    };
  }

  // Library

  Widget _library(BuildContext context, UsageSummary summary) {
    final areas = [for (final area in summary.visible) if (area != UsageArea.learning) area];
    final bytes = areas.fold(0, (total, area) => total + (_facts.library[area]?.bytes ?? 0));
    final divider = Container(height: 0.5, color: TegnalColors.separator.resolveFrom(context));
    return UsageSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(L10n.text('Library'), style: _headline(context)),
          for (final (index, area) in areas.indexed) ...[
            const SizedBox(height: 12),
            if (index > 0) ...[divider, const SizedBox(height: 12)],
            Row(
              children: [
                SizedBox(width: 20, child: area.icon(15, area.tint.resolveFrom(context))),
                const SizedBox(width: 6),
                Text(area.title, style: TegnalType.style(15, weight: FontWeight.w600, color: area.tint.resolveFrom(context))),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (position, metric) in [
                  UsageMetric(title: 'usage.saved', value: UsageFormat.count(_facts.library[area]?.saved ?? 0)),
                  UsageMetric(title: 'Folders', value: UsageFormat.count(_facts.library[area]?.folders ?? 0)),
                  UsageMetric(title: 'Downloads', value: UsageFormat.count(_facts.library[area]?.downloads ?? 0)),
                ].indexed) ...[
                  if (position > 0) const SizedBox(width: 12),
                  Expanded(child: metric),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Text(
              L10n.text('usage.savedAllTime', [
                UsageFormat.count(summary.value(UsageKind.saves, area).toInt()),
                UsageFormat.count(summary.value(UsageKind.downloads, area).toInt()),
              ]),
              style: TegnalType.style(12, color: _secondary(context)),
            ),
          ],
          if (bytes > 0) ...[
            const SizedBox(height: 12),
            divider,
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: Text(L10n.text('usage.downloadStorage'), style: TegnalType.style(15, color: _label(context)))),
                Text(FileByteCount.format(bytes, language: L10n.language), style: TegnalType.style(15, color: _secondary(context))),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // Highlights

  Widget? _highlights(BuildContext context, UsageSummary summary) {
    final rows = [for (final row in _facts.highlights) if (summary.visible.contains(row.area)) row];
    if (rows.isEmpty) return null;
    return UsageSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(L10n.text('usage.highlights'), style: _headline(context)),
          const SizedBox(height: 2),
          Text(L10n.text('usage.highlightsDetail'), style: TegnalType.style(12, color: _secondary(context))),
          for (final row in rows) ...[
            const SizedBox(height: 12),
            MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      row.area.icon(12, row.area.tint.resolveFrom(context)),
                      const SizedBox(width: 6),
                      Text(L10n.text(row.titleKey), style: TegnalType.style(12, weight: FontWeight.w600, color: row.area.tint.resolveFrom(context))),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(row.names.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis, style: TegnalType.style(15, color: _label(context))),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  // Everything else

  Widget _activity(BuildContext context, UsageSummary summary) => UsageSurface(
    child: _grid([
      UsageMetric(title: 'Searches', value: UsageFormat.count(summary.sum(UsageKind.searches).toInt()), icon: CupertinoIcons.search),
      UsageMetric(
        title: 'usage.chatMessages',
        value: UsageFormat.count(summary.ledger.valueOf(UsageKind.messages).toInt()),
        icon: CupertinoIcons.bubble_left_bubble_right,
      ),
      if (summary.visible.contains(UsageArea.comics) || summary.visible.contains(UsageArea.image)) ...[
        UsageMetric(title: 'usage.aiPages', value: UsageFormat.count(summary.sum(UsageKind.aiPages).toInt()), icon: CupertinoIcons.sparkles),
        UsageMetric(
          title: 'usage.standardPages',
          value: UsageFormat.count(summary.sum(UsageKind.standardPages).toInt()),
          icon: CupertinoIcons.textformat,
        ),
      ],
    ], spacing: 14),
  );

  Widget _privacy(BuildContext context, UsageSummary summary) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _label2(context, CupertinoIcons.lock, L10n.text('usage.privacy'), 13),
      if (PrivacySettings.isIncognito) ...[const SizedBox(height: 8), _label2(context, CupertinoIcons.eye_slash, L10n.text('usage.incognito'), 13)],
      if (summary.hidden.isNotEmpty) ...[
        const SizedBox(height: 8),
        _label2(context, CupertinoIcons.hand_raised, L10n.text('usage.hiddenModes'), 13),
      ],
    ],
  );

  /// A secondary `Label`: an icon before text that wraps.
  Widget _label2(BuildContext context, IconData icon, String text, double size) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Icon(icon, size: size + 1, color: _secondary(context)),
      ),
      const SizedBox(width: 6),
      Expanded(child: Text(text, style: TegnalType.style(size, color: _secondary(context)))),
    ],
  );

  /// Two columns, as iOS's `Grid` lays out the metrics.
  Widget _grid(List<UsageMetric> metrics, {required double spacing}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var row = 0; row < metrics.length; row += 2) ...[
        if (row > 0) SizedBox(height: spacing),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: metrics[row]),
            const SizedBox(width: 20),
            Expanded(child: row + 1 < metrics.length ? metrics[row + 1] : const SizedBox.shrink()),
          ],
        ),
      ],
    ],
  );
}

// Parts

extension UsageAreaPresentation on UsageArea {
  String get title => L10n.text(switch (this) {
    UsageArea.comics => 'Comics Mode',
    UsageArea.image => 'Image Mode',
    UsageArea.video => 'Video Mode',
    UsageArea.learning => 'Learning Mode',
  });

  CupertinoDynamicColor get tint => switch (this) {
    UsageArea.comics => SystemColors.orange,
    UsageArea.image => SystemColors.blue,
    UsageArea.video => SystemColors.red,
    UsageArea.learning => SystemColors.green,
  };

  /// The SF Symbol iOS shows, or its nearest Cupertino icon.
  Widget icon(double size, Color color) => switch (this) {
    UsageArea.comics => Icon(CupertinoIcons.book_fill, size: size, color: color),
    UsageArea.image => Icon(CupertinoIcons.photo_fill, size: size, color: color),
    UsageArea.video => Icon(CupertinoIcons.play_rectangle_fill, size: size, color: color),
    UsageArea.learning => StudyIcon('graduationcap.fill', size: size, color: color),
  };

  /// The white glyph inside the area's tile.
  Widget glyph(double size) => icon(size, CupertinoColors.white);
}

/// The surface the Usage page's cards sit on: iOS's `TasteSurface`, on the grouped background.
class UsageSurface extends StatelessWidget {
  const UsageSurface({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(18),
    decoration: ShapeDecoration(
      color: FormColors.listRow.resolveFrom(context),
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(22)),
    ),
    child: child,
  );
}

/// One figure under its caption.
class UsageMetric extends StatelessWidget {
  const UsageMetric({super.key, required this.title, required this.value, this.icon});
  final String title;
  final String value;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[Icon(icon, size: 13, color: secondary), const SizedBox(width: 6)],
              Flexible(
                child: Text(L10n.text(title), maxLines: 1, overflow: TextOverflow.ellipsis, style: TegnalType.style(12, color: secondary)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: TegnalType.style(
                20,
                weight: FontWeight.w600,
                color: TegnalColors.label.resolveFrom(context),
              ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ),
        ],
      ),
    );
  }
}

/// Weeks as bars, oldest on the left. Time is drawn in minutes, or in hours once a week passes three.
class UsageWeekChart extends StatelessWidget {
  const UsageWeekChart({super.key, required this.weeks, required this.tint, this.height = 150, this.axes = true});
  final List<UsageWeek> weeks;
  final Color tint;
  final double height;
  final bool axes;

  @override
  Widget build(BuildContext context) {
    final peak = weeks.fold(0.0, (top, week) => math.max(top, week.value));
    final divisor = peak >= 3 * 3600 ? 3600.0 : 60.0;
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final chart = SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: _WeekChartPainter(
          values: [for (final week in weeks) week.value / divisor],
          labels: [for (final week in weeks) UsageFormat.monthDay(week.start)],
          accent: tint,
          text: secondary,
          grid: TegnalColors.separator.resolveFrom(context),
          axes: axes,
        ),
      ),
    );
    if (!axes) return chart;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(L10n.text(divisor == 3600 ? 'usage.hours' : 'usage.minutes'), style: TegnalType.style(11, color: secondary)),
        const SizedBox(height: 4),
        chart,
      ],
    );
  }
}

class _WeekChartPainter extends CustomPainter {
  _WeekChartPainter({required this.values, required this.labels, required this.accent, required this.text, required this.grid, required this.axes});
  final List<double> values;
  final List<String> labels;
  final Color accent;
  final Color text;
  final Color grid;
  final bool axes;

  TextPainter _label(String value) => TextPainter(
    text: TextSpan(text: value, style: TegnalType.style(11, color: text)),
    textDirection: TextDirection.ltr,
  )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final top = values.reduce(math.max);
    // Round steps, three or so of them, as Swift Charts picks its marks.
    final step = _step(top);
    final peak = math.max(step, (top / step).ceil() * step);
    final labelHeight = axes ? 18.0 : 0.0;
    final ticks = [for (var value = 0.0; value <= peak + step / 2; value += step) value];
    final axisWidth = axes ? ticks.map((tick) => _label(_number(tick)).width).reduce(math.max) + 6 : 0.0;
    final chart = Rect.fromLTRB(axisWidth, axes ? 6 : 0, size.width, size.height - labelHeight);
    if (axes) {
      final line = Paint()
        ..color = grid
        ..strokeWidth = 0.5;
      for (final tick in ticks) {
        final y = chart.bottom - chart.height * tick / peak;
        canvas.drawLine(Offset(chart.left, y), Offset(chart.right, y), line);
        final label = _label(_number(tick));
        label.paint(canvas, Offset(0, y - label.height / 2));
      }
    }
    final slot = chart.width / values.length;
    final width = math.max(2.0, slot * 0.6);
    final bar = Paint()
      ..shader = LinearGradient(
        colors: [accent, accent.withValues(alpha: 0.75)],
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
      ).createShader(chart);
    for (final (index, value) in values.indexed) {
      final x = chart.left + slot * index + (slot - width) / 2;
      if (value > 0) {
        final height = math.max(1.0, chart.height * value / peak);
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, chart.bottom - height, width, height), const Radius.circular(3)), bar);
      }
      // A date under every fourth week, the first being this week's fourth back, as iOS strides them.
      if (axes && (values.length - 1 - index) % 4 == 0) {
        final label = _label(labels[index]);
        label.paint(canvas, Offset(math.min(size.width - label.width, math.max(chart.left, x + width / 2 - label.width / 2)), chart.bottom + 4));
      }
    }
  }

  static double _step(double top) {
    if (top <= 0) return 1;
    final raw = top / 3;
    final magnitude = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    for (final factor in const [1, 2, 5, 10]) {
      if (raw <= factor * magnitude) return factor * magnitude;
    }
    return 10 * magnitude;
  }

  static String _number(double value) => value == value.roundToDouble() ? '${value.toInt()}' : value.toStringAsFixed(1);

  @override
  bool shouldRepaint(_WeekChartPainter old) =>
      old.accent != accent || old.axes != axes || old.values.length != values.length || old.values.indexed.any((entry) => values[entry.$1] != entry.$2);
}

/// The page's numbers and dates in the app's language, as iOS formats them.
abstract final class UsageFormat {
  /// "3 hr, 20 min" in the app's language; under a minute shows as 0 min. Two days or more shows hours only.
  static String duration(double seconds) {
    final minutes = (math.max(0.0, seconds) / 60).floor();
    final hours = minutes ~/ 60, rest = minutes % 60;
    final hoursOnly = minutes * 60 >= 86400 * 2;
    final language = L10n.language;
    String hour(int value) => switch (language) {
      'ko' => '${count(value)}시간',
      'ja' => '${count(value)} 時間',
      _ => '${count(value)} hr',
    };
    String minute(int value) => switch (language) {
      'ko' => '$value분',
      'ja' => '$value 分',
      _ => '$value min',
    };
    final parts = [if (hours > 0) hour(hours), if (!hoursOnly && (rest > 0 || hours == 0)) minute(rest)];
    return parts.join(language == 'en' || (language != 'ko' && language != 'ja') ? ', ' : ' ');
  }

  static String count(int value) => '$value'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

  static String days(int value) => value == 1 ? L10n.text('usage.oneDay') : L10n.text('usage.dayCount', [count(value)]);

  static String date(DateTime date) => switch (L10n.language) {
    'ko' => '${date.year}년 ${date.month}월 ${date.day}일',
    'ja' => '${date.year}年${date.month}月${date.day}日',
    _ => '${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][date.month - 1]} ${date.day}, ${date.year}',
  };

  static String monthDay(UsageDay day) {
    final (_, month, date) = day.civil;
    return switch (L10n.language) {
      'ko' => '$month. $date.',
      _ => '$month/$date',
    };
  }
}

// Facts read from the libraries

class UsageLibrary {
  const UsageLibrary({this.saved = 0, this.folders = 0, this.downloads = 0, this.bytes = 0});
  final int saved, folders, downloads, bytes;
}

class UsageLearning {
  const UsageLearning({this.gems = 0, this.cards = 0, this.fails = 0, this.lessons = 0, this.answers = 0, this.courses = 0});
  final int gems, cards, fails, lessons, answers, courses;
}

class UsageHighlight {
  const UsageHighlight({required this.area, required this.titleKey, required this.names});
  final UsageArea area;
  final String titleKey;
  final List<String> names;
}

/// What the libraries and learning mode already keep, read when the page opens.
class UsageFacts {
  UsageFacts({Map<UsageArea, UsageLibrary>? library, this.learning = const UsageLearning(), List<UsageHighlight>? highlights})
    : library = library ?? {},
      highlights = highlights ?? [];

  final Map<UsageArea, UsageLibrary> library;
  final UsageLearning learning;
  final List<UsageHighlight> highlights;

  static int _value(int? Function() read) {
    try {
      return read() ?? 0;
    } on Object {
      return 0;
    }
  }

  static UsageFacts load(UsageSources sources, {required bool hidden}) {
    final downloads = [
      for (final item in DownloadStore.shared?.items ?? const <WorkDownload>[])
        if (item.status == WorkDownloadStatus.completed) item,
    ];
    final comicsDownloads = [for (final item in downloads) if (item.mode == WorkDownloadMode.manga) item];
    final imageDownloads = [for (final item in downloads) if (item.mode == WorkDownloadMode.booru) item];
    final memo = sources.database?.dbWriter, images = sources.images?.database;
    final library = <UsageArea, UsageLibrary>{
      UsageArea.comics: UsageLibrary(
        saved: _value(
          () => memo?.value<int>('''
            SELECT COUNT(*) FROM works w WHERE NOT EXISTS (SELECT 1 FROM folder_works fw WHERE fw.work_id = w.id)
            OR EXISTS (SELECT 1 FROM folder_works fw JOIN folders f ON f.id = fw.folder_id WHERE fw.work_id = w.id AND (f.sync_id IS NULL OR f.sync_id != 'downloads'))
            '''),
        ),
        folders: _value(() => memo?.value<int>("SELECT COUNT(*) FROM folders WHERE sync_id IS NULL OR sync_id NOT IN ('downloads', 'unsorted')")),
        downloads: comicsDownloads.length,
        bytes: comicsDownloads.fold(0, (total, item) => total + item.bytes),
      ),
      UsageArea.image: UsageLibrary(
        saved: _value(() => images?.value<int>("SELECT COUNT(*) FROM favorites WHERE folder_id != 'downloads'")),
        folders: _value(
          () => images?.value<int>("SELECT COUNT(*) FROM folders WHERE id != 'downloads' AND id != 'unsorted' AND id NOT GLOB ?", [
            '${BooruFolder.uncategorizedPrefix}*',
          ]),
        ),
        downloads: imageDownloads.length,
        bytes: imageDownloads.fold(0, (total, item) => total + item.bytes),
      ),
    };
    final videos = VideoStore.shared;
    library[UsageArea.video] = UsageLibrary(
      saved: videos.allSaved.where((entry) => entry.folderID != VideoFolder.downloadsID).length,
      folders: videos.allFolders.where((folder) => !folder.isDownloads).length,
      downloads: VideoDownloads.shared.finished.length,
      bytes: VideoDownloads.shared.totalBytes,
    );
    final lab = LabStore.shared;
    final courses = LearningCourses.shared;
    final learning = UsageLearning(
      gems: _value(() => lab.income),
      cards: lab.progress.cards.length,
      fails: lab.progress.fails.length,
      lessons: _value(() => images?.value<int>('SELECT COUNT(*) FROM study_lessons')),
      answers: _value(() => images?.value<int>('SELECT COALESCE(SUM(answered), 0) FROM study_days')),
      courses: _value(() => courses.all.where((course) => courses.owned(course)).length),
    );

    // This year's favourites, from the Recap's own analysis of each mode; a hidden mode is not read at all.
    final highlights = <UsageHighlight>[];
    final taste = sources.taste;
    TasteRecap? year(TasteMode mode) {
      try {
        return taste!.recapIndex(mode).recap(period: TastePeriod.year, offset: 0, rediscovers: false);
      } on Object {
        return null;
      }
    }

    if (taste != null && taste.control.enabled) {
      if (!hidden) {
        if (year(TasteMode.comics) case final recap?) {
          final artists = [for (final person in recap.people) if (person.role == RecapRole.artist) person.name].take(3).toList();
          if (artists.isNotEmpty) highlights.add(UsageHighlight(area: UsageArea.comics, titleKey: 'usage.topArtists', names: artists));
          final tags = recap.tags.take(5).map((tag) => RecapText.tag(tag.name)).toList();
          if (tags.isNotEmpty) highlights.add(UsageHighlight(area: UsageArea.comics, titleKey: 'usage.topComicsTags', names: tags));
        }
      }
      if (year(TasteMode.booru) case final recap?) {
        final tags = recap.tags.take(5).map((tag) => RecapText.tag(tag.name)).toList();
        if (tags.isNotEmpty) highlights.add(UsageHighlight(area: UsageArea.image, titleKey: 'usage.topImageTags', names: tags));
      }
    }
    if (!hidden) {
      try {
        final index = VideoRecapIndex(
          saved: [for (final entry in videos.allSaved) if (entry.folderID != VideoFolder.downloadsID) entry],
          history: videos.allHistory,
          timeZone: taste?.control.timeZone ?? TasteControl.currentTimeZone,
        );
        final channels = (index.recap(period: TastePeriod.year, offset: 0)?.people ?? const <RecapPerson>[]).take(3).map((person) => person.name).toList();
        if (channels.isNotEmpty) highlights.add(UsageHighlight(area: UsageArea.video, titleKey: 'usage.topChannels', names: channels));
      } on Object {
        // No video highlights.
      }
    }
    return UsageFacts(library: library, learning: learning, highlights: highlights);
  }
}
