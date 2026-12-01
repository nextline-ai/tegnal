import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/lab/member_since.dart';
import '../../core/support/l10n.dart';
import '../design/app_sheet.dart';
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import 'lab_kit.dart';
import 'lab_obtain_ceremony.dart' show TegnalMarkPainter;

// The member badge: since when this person has used TEGNAL, and their tier. Ported from `MemberBadgeView.swift`.

/// How a tier looks: a dark card lit by its own metal.
abstract final class MemberBadgeStyle {
  static List<Color> metal(MemberTier tier) => switch (tier) {
    MemberTier.founder => const [Color(0xFFFFE29A), Color(0xFFE0A21C), Color(0xFF8A5A00)],
    MemberTier.early => const [Color(0xFFE6E9F2), Color(0xFF9AA3B8), Color(0xFF4B5263)],
    MemberTier.member => const [Color(0xFFF0C7A0), Color(0xFFB87A4B), Color(0xFF5E3A1E)],
  };

  static List<Color> ground(MemberTier tier) => switch (tier) {
    MemberTier.founder => const [Color(0xFF2A2118), Color(0xFF0E0E10)],
    MemberTier.early => const [Color(0xFF1D2233), Color(0xFF0B0C12)],
    MemberTier.member => const [Color(0xFF27201C), Color(0xFF0F0E0E)],
  };

  static String title(MemberTier tier) => L10n.text('member.tier.${tier.name}');

  /// "2026년 10월부터" / "Since October 2026" / "2026年10月から".
  static String since(double seconds) {
    final date = DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
    final month = switch (L10n.language) {
      'ko' => '${date.year}년 ${date.month}월',
      'ja' => '${date.year}年${date.month}月',
      _ => '${const ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'][date.month - 1]} ${date.year}',
    };
    return L10n.text('member.since', [month]);
  }

  /// "Day 52 together" in the first year, "2 years together" after.
  static String tenure(double since, [double? now]) {
    final today = now ?? DateTime.now().millisecondsSinceEpoch / 1000;
    final years = MemberSince.years(since, today);
    return years > 0 ? L10n.text('member.years', ['$years']) : L10n.text('member.days', ['${MemberSince.days(since, today)}']);
  }

  static double get now => DateTime.now().millisecondsSinceEpoch / 1000;
}

/// The medallion: the symbol struck in the tier's metal inside a ring, with the year mark beside it once a year has passed.
class MemberMedallion extends StatelessWidget {
  const MemberMedallion({super.key, required this.tier, required this.years, this.size = 64});
  final MemberTier tier;
  final int years;
  final double size;

  @override
  Widget build(BuildContext context) {
    final metal = MemberBadgeStyle.metal(tier);
    return ExcludeSemantics(
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: metal),
                boxShadow: [BoxShadow(color: metal[1].withValues(alpha: 0.45), blurRadius: size * 0.18, offset: Offset(0, size * 0.05))],
              ),
            ),
            Padding(
              padding: EdgeInsets.all(size * 0.07),
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xD9FFFFFF).withValues(alpha: 0.7), width: size * 0.04),
                ),
              ),
            ),
            SizedBox(
              width: size * 0.9,
              height: size * 0.9,
              child: CustomPaint(painter: TegnalMarkPainter(metal[2].withValues(alpha: 0.92))),
            ),
            if (years > 0)
              Positioned(
                right: -size * 0.02,
                bottom: -size * 0.02,
                child: Container(
                  width: size * 0.34,
                  height: size * 0.34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: metal[0],
                    border: Border.all(color: metal[2].withValues(alpha: 0.6)),
                  ),
                  child: Text(
                    '$years',
                    style: TextStyle(fontSize: size * 0.2, fontWeight: FontWeight.w800, color: metal[2]),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The member card in the lab's 코스 tab, beside who made TEGNAL: since when this person has been with it, and their tier.
/// A tap explains the tiers and how the date was found.
class MemberBadgeCard extends StatelessWidget {
  const MemberBadgeCard({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: MemberBadge.shared,
    builder: (context, _) {
      final since = MemberBadge.shared.since, tier = MemberBadge.shared.tier;
      if (since == null || tier == null) return const SizedBox.shrink();
      final metal = MemberBadgeStyle.metal(tier);
      final label = '${MemberBadgeStyle.title(tier)}, ${MemberBadgeStyle.since(since.date)}, ${MemberBadgeStyle.tenure(since.date)}';
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Semantics(
          button: true,
          label: label,
          hint: L10n.text('member.hint'),
          excludeSemantics: true,
          child: LabPress(
            key: const Key('member.badge'),
            label: label,
            onTap: () => showMemberBadge(context),
            child: Container(
              padding: const EdgeInsets.all(18),
              decoration: ShapeDecoration(
                gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: MemberBadgeStyle.ground(tier)),
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(22),
                  side: BorderSide(color: metal[1].withValues(alpha: 0.35)),
                ),
              ),
              child: Row(
                children: [
                  MemberMedallion(tier: tier, years: MemberSince.years(since.date, MemberBadgeStyle.now)),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          MemberBadgeStyle.title(tier).toUpperCase(),
                          style: LabFont.text(11, weight: FontWeight.w800, color: metal[0], tracking: 1.4),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          MemberBadgeStyle.since(since.date),
                          style: LabFont.text(19, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          MemberBadgeStyle.tenure(since.date),
                          style: LabFont.text(13, weight: FontWeight.w500, color: const Color(0x99FFFFFF)),
                        ),
                      ],
                    ),
                  ),
                  const Icon(CupertinoIcons.chevron_right, size: 14, color: Color(0x66FFFFFF)),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// The badge as a Settings row, in the developer's section: the medallion, the tier and since when.
/// Settings' top level: the member badge in a section of its own between Help & About and the
/// developer, shown only to someone who has one.
class MemberBadgeSection extends StatelessWidget {
  const MemberBadgeSection({super.key});

  @override
  Widget build(BuildContext context) {
    if (MemberBadge.shared.since == null || MemberBadge.shared.tier == null) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FormSection(rowColor: FormColors.listRow.resolveFrom(context), children: const [MemberBadgeRow()]),
        const SizedBox(height: 28),
      ],
    );
  }
}

class MemberBadgeRow extends StatelessWidget {
  const MemberBadgeRow({super.key, this.separatorInset = 56});
  final double separatorInset;

  @override
  Widget build(BuildContext context) {
    final since = MemberBadge.shared.since, tier = MemberBadge.shared.tier;
    if (since == null || tier == null) return const SizedBox.shrink();
    return Semantics(
      button: true,
      hint: L10n.text('member.hint'),
      child: FormRow(
        key: const Key('settings.member'),
        separatorInset: separatorInset,
        minHeight: 60,
        onTap: () => showMemberBadge(context),
        child: Row(
          children: [
            MemberMedallion(tier: tier, years: MemberSince.years(since.date, MemberBadgeStyle.now), size: 34),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(MemberBadgeStyle.title(tier), style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context))),
                  const SizedBox(height: 2),
                  Text(
                    '${MemberBadgeStyle.since(since.date)} · ${MemberBadgeStyle.tenure(since.date)}',
                    style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the badge means: the medallion large, the tiers, and how sure the date is.
Future<void> showMemberBadge(BuildContext context) => showAppSheet<void>(context, builder: (context, controller) => MemberBadgeSheet(controller: controller));

class MemberBadgeSheet extends StatelessWidget {
  const MemberBadgeSheet({super.key, this.controller});
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final since = MemberBadge.shared.since, tier = MemberBadge.shared.tier;
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context), label = TegnalColors.label.resolveFrom(context);
    return ColoredBox(
      color: CupertinoColors.systemGroupedBackground.resolveFrom(context),
      child: Column(
        children: [
          SheetNavigationBar(
            title: L10n.text('member.title'),
            leading: CupertinoButton(padding: EdgeInsets.zero, onPressed: () => Navigator.of(context).maybePop(), child: Text(L10n.text('Close'))),
          ),
          Expanded(
            child: since == null || tier == null
                ? const SizedBox.shrink()
                : ListView(
                    controller: controller,
                    padding: const EdgeInsets.only(bottom: 32),
                    children: [
                      FormSection(
                        children: [
                          Semantics(
                            container: true,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
                              child: Column(
                                children: [
                                  MemberMedallion(tier: tier, years: MemberSince.years(since.date, MemberBadgeStyle.now), size: 112),
                                  const SizedBox(height: 14),
                                  Text(MemberBadgeStyle.title(tier), style: TegnalType.style(22, weight: FontWeight.w700, color: label)),
                                  const SizedBox(height: 6),
                                  Text(MemberBadgeStyle.since(since.date), style: TegnalType.style(17, weight: FontWeight.w600, color: secondary)),
                                  const SizedBox(height: 4),
                                  Text(MemberBadgeStyle.tenure(since.date), style: TegnalType.style(15, color: secondary)),
                                  const SizedBox(height: 10),
                                  Text(L10n.text('member.thanks'), textAlign: TextAlign.center, style: TegnalType.style(16, color: label)),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      FormSection(
                        header: Text(L10n.text('member.tiers')),
                        footer: Text(L10n.text('member.yearMarks')),
                        children: [
                          for (final each in MemberTier.values)
                            FormRow(
                              separatorInset: 62,
                              child: Semantics(
                                selected: each == tier,
                                child: Row(
                                  children: [
                                    MemberMedallion(tier: each, years: 0, size: 34),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            MemberBadgeStyle.title(each),
                                            style: TegnalType.style(17, weight: each == tier ? FontWeight.w700 : FontWeight.w400, color: label),
                                          ),
                                          Text(L10n.text('member.tier.${each.name}.detail'), style: TegnalType.style(13, color: secondary)),
                                        ],
                                      ),
                                    ),
                                    if (each == tier)
                                      Semantics(
                                        label: L10n.text('member.yours'),
                                        child: Icon(CupertinoIcons.checkmark_alt, color: TegnalColors.tint.resolveFrom(context)),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                      FormSection(
                        header: Text(L10n.text('member.basis')),
                        footer: Text(L10n.text('member.basis.footer')),
                        children: [
                          FormRow(
                            child: Row(
                              children: [
                                Icon(since.source == MemberSource.appStore ? CupertinoIcons.checkmark_seal : CupertinoIcons.calendar, size: 20, color: TegnalColors.tint.resolveFrom(context)),
                                const SizedBox(width: 12),
                                Expanded(child: Text(L10n.text('member.source.${since.source.name}'))),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
