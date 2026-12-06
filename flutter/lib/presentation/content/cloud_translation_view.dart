import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/chat/cloud_translation.dart';
import '../../core/support/l10n.dart';
import '../booru/booru_post_view.dart' show openExternalLink;
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';
import '../study_mode/study_symbols.dart' show studySymbol;
import 'image_translation.dart' show AITranslationModel;
import 'reader_models.dart';

/// Translation settings → AI Translation (`CloudTranslationSettingsView`): this week's pages, the tier that sets them, and
/// the reader's own API key.
class CloudTranslationSettingsView extends StatefulWidget {
  const CloudTranslationSettingsView({super.key, required this.translator});
  final CloudTranslator translator;

  /// The settings row's value.
  static String summary(CloudTranslator translator) {
    if (translator.usesOwnKey) return L10n.text('Own API Key');
    if (!translator.usesServer) return L10n.text('Off');
    final pages = translator.pages;
    if (pages == null) return '';
    if (pages.isUnlimited()) return L10n.text('Unlimited');
    return L10n.text('%@ Pages Left', ['${pages.weeklyLeft}']);
  }

  @override
  State<CloudTranslationSettingsView> createState() => _CloudTranslationSettingsViewState();
}

class _CloudTranslationSettingsViewState extends State<CloudTranslationSettingsView> {
  @override
  void initState() {
    super.initState();
    widget.translator.refresh();
  }

  static String _when(DateTime date) => cloudTranslationTime(date);

  @override
  Widget build(BuildContext context) {
    final translator = widget.translator;
    final row = FormColors.listRow.resolveFrom(context);
    return ListenableBuilder(
      listenable: translator,
      builder: (context, _) {
        final pages = translator.pages;
        final status = translator.status;
        final tier = status?.tier ?? '';
        final serverPages = !translator.usesOwnKey && translator.usesServer;
        // A tier code's limited-time pages: a card that says so, and when they end (2026-12-06 (d)).
        final rung = serverPages && status != null && pages != null
            ? status.ranks
                  .where((r) => r.rank == status.rank && r.kind != CloudTranslationRankKind.base && r.kind != CloudTranslationRankKind.review)
                  .firstOrNull
            : null;
        final base = status?.ranks.where((r) => r.kind == CloudTranslationRankKind.base).firstOrNull;
        return SettingsPage(
          title: L10n.text('AI Translation'),
          children: [
            if (rung != null) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: CloudTranslationBenefitCard(rung: rung, base: base, baseWeekly: pages?.base?.weekly),
              ),
              const SizedBox(height: 26),
            ],
            FormSection(
              rowColor: row,
              header: Text(L10n.text('Pages')),
              footer: Text(L10n.text('cloudTranslation.pages.footer')),
              children: [
                if (translator.usesOwnKey)
                  SettingsValueRow(title: L10n.text('This Week'), value: L10n.text('Own API Key'))
                // Claude AI Translation is off: there are no pages to count, and the server isn't asked.
                else if (!translator.usesServer)
                  FormRow(
                    child: Text(
                      L10n.text('cloudTranslation.switchedOff'),
                      style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                    ),
                  )
                else if (pages == null)
                  const FormRow(child: Center(child: CupertinoActivityIndicator()))
                else if (pages.isUnlimited() && pages.unlimitedUntil != null) ...[
                  SettingsValueRow(title: L10n.text('This Week'), value: L10n.text('Unlimited')),
                  SettingsValueRow(title: L10n.text('Unlimited Until'), value: _when(pages.unlimitedUntil!)),
                ] else if (pages.daily case final daily?) ...[
                  // Pages refill each day (00:00 KST) up to the most a device holds.
                  SettingsValueRow(title: L10n.text('cloudTranslation.left'), value: L10n.text('%1\$@ of %2\$@ Pages Left', ['${pages.weeklyLeft}', '${pages.weekly}'])),
                  if (pages.weeklyLeft >= pages.weekly)
                    SettingsValueRow(title: L10n.text('Refills'), value: L10n.text('cloudTranslation.full'))
                  else if (daily > 0 && pages.resetsAt != null)
                    SettingsValueRow(title: L10n.text('Refills'), value: L10n.text('cloudTranslation.refill', ['$daily', _when(pages.resetsAt!)])),
                  if (pages.sharedMax case final most? when most > 0)
                    SettingsValueRow(
                      title: L10n.text('cloudTranslation.sharedBack'),
                      value: L10n.text('cloudTranslation.sharedBack.value', ['${pages.shared ?? 0}', '$most']),
                    ),
                ] else ...[
                  SettingsValueRow(title: L10n.text('This Week'), value: L10n.text('%1\$@ of %2\$@ Pages Left', ['${pages.weeklyLeft}', '${pages.weekly}'])),
                  if (pages.resetsAt case final resets?) SettingsValueRow(title: L10n.text('Refills'), value: _when(resets)),
                ],
                if (tier.isNotEmpty && !translator.usesOwnKey) SettingsValueRow(title: L10n.text('Tier'), value: tier),
                if (serverPages && pages?.base != null)
                  SettingsValueRow(
                    title: L10n.text('cloudTranslation.base'),
                    value: L10n.text('cloudTranslation.base.value', ['${pages!.base!.weekly}', '${pages.base!.daily}']),
                  ),
                if (serverPages && status != null && pages != null && status.attestMode != 'off')
                  SettingsValueRow(
                    title: L10n.text('cloudTranslation.verified'),
                    value: L10n.text(status.verified ? 'cloudTranslation.verified.yes' : 'cloudTranslation.verified.no'),
                  ),
              ],
            ),
            if (serverPages && status != null && status.ranks.length > 1) ...[
              const SizedBox(height: 26),
              FormSection(
                rowColor: row,
                children: [
                  SettingsLinkRow(
                    key: const ValueKey('cloudTranslation.ranks'),
                    title: L10n.text('cloudTranslation.ranks'),
                    icon: CupertinoIcons.sparkles,
                    onTap: () => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => CloudTranslationRanksView(status: status))),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 26),
            FormSection(
              rowColor: row,
              footer: Text(L10n.text('cloudTranslation.key.footer')),
              children: [
                SettingsLinkRow(
                  key: const ValueKey('cloudTranslation.key'),
                  title: L10n.text('Your API Key'),
                  value: translator.usesOwnKey ? translator.key.provider.title : L10n.text('Off'),
                  onTap: () async {
                    await Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => CloudTranslationKeyView(keys: translator.key, translator: translator)));
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
            const SizedBox(height: 26),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(L10n.text('cloudTranslation.privacy'), style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context))),
            ),
          ],
        );
      },
    );
  }
}

/// A day for the tier pages, in the app's language: 2027년 2월 28일, 2027年2月28日, Feb 28, 2027.
String cloudTranslationDay(DateTime date) {
  final local = date.toLocal();
  return switch (L10n.language) {
    'ko' => '${local.year}년 ${local.month}월 ${local.day}일',
    'ja' => '${local.year}年${local.month}月${local.day}日',
    _ => '${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][local.month - 1]} ${local.day}, ${local.year}',
  };
}

/// A tier's colours: testers violet to pink, contributors orange to pink, admins gold (as on iOS).
List<Color> cloudTranslationRankColors(CloudTranslationRankKind? kind) => switch (kind) {
  CloudTranslationRankKind.tester => const [Color(0xFF5C45F2), Color(0xFFB040ED), Color(0xFFFA5C9E)],
  CloudTranslationRankKind.contributor => const [Color(0xFFFA7329), Color(0xFFF5456B), Color(0xFFD42E9E)],
  CloudTranslationRankKind.admin => const [Color(0xFFED9E1A), Color(0xFFFA6E33), Color(0xFFDB385C)],
  _ => const [Color(0xFF8E8E93), Color(0xFFAEAEB2)],
};

/// The tier's symbol: SF Symbols' person, flask, ladybug and crown where the icon font has them.
Widget cloudTranslationRankSymbol(CloudTranslationRankKind? kind, {required double size, required Color color}) => switch (kind) {
  CloudTranslationRankKind.admin => studySymbol('crown.fill', size: size, color: color) ?? Icon(CupertinoIcons.star_fill, size: size, color: color),
  CloudTranslationRankKind.contributor => Icon(CupertinoIcons.ant_fill, size: size, color: color),
  CloudTranslationRankKind.tester => Icon(CupertinoIcons.lab_flask_solid, size: size, color: color),
  CloudTranslationRankKind.base => Icon(CupertinoIcons.person_fill, size: size, color: color),
  _ => Icon(CupertinoIcons.checkmark_seal_fill, size: size, color: color),
};

/// The limited-time benefit (`CloudTranslationBenefitCard` on iOS): a bright card with the tier, its pages next to the
/// base, and how long they last; after the end, a quiet thank-you that says the pages are back to the base.
class CloudTranslationBenefitCard extends StatefulWidget {
  const CloudTranslationBenefitCard({super.key, required this.rung, this.base, this.baseWeekly});
  final CloudTranslationRank rung;
  final CloudTranslationRank? base;
  final int? baseWeekly;

  @override
  State<CloudTranslationBenefitCard> createState() => _CloudTranslationBenefitCardState();
}

class _CloudTranslationBenefitCardState extends State<CloudTranslationBenefitCard> with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200), lowerBound: 0.45);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse
        ..stop()
        ..value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  String get _endText {
    final last = widget.rung.lastDay;
    if (last == null) return L10n.text('cloudTranslation.benefit.noEnd');
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final local = last.toLocal();
    final left = DateTime(local.year, local.month, local.day).difference(today).inHours ~/ 24;
    return left <= 0
        ? L10n.text('cloudTranslation.benefit.lastDay', [cloudTranslationDay(last)])
        : L10n.text('cloudTranslation.benefit.until', [cloudTranslationDay(last), '$left']);
  }

  static String _times(double value) => value == value.roundToDouble() ? '${value.round()}' : value.toStringAsFixed(1);

  Widget _chip(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(color: const Color(0x33FFFFFF), borderRadius: BorderRadius.circular(99)),
    child: Text(text, style: TegnalType.style(15, weight: FontWeight.w600, color: const Color(0xFFFFFFFF))),
  );

  @override
  Widget build(BuildContext context) {
    final rung = widget.rung;
    if (rung.until case final until? when !until.isAfter(DateTime.now())) return _ended(context);
    const white = Color(0xFFFFFFFF);
    final colors = cloudTranslationRankColors(rung.kind);
    final base = widget.base;
    final baseWeekly = base?.weekly ?? widget.baseWeekly ?? 0;
    return Semantics(
      container: true,
      identifier: 'cloudTranslation.benefit',
      child: Container(
        key: const ValueKey('cloudTranslation.benefit'),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
          borderRadius: BorderRadius.circular(22),
          boxShadow: [BoxShadow(color: colors.last.withValues(alpha: 0.35), blurRadius: 28, offset: const Offset(0, 6))],
        ),
        child: Stack(
          children: [
            const Positioned(top: -14, right: -18, child: Icon(CupertinoIcons.sparkles, size: 110, color: Color(0x2EFFFFFF))),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(color: const Color(0x38FFFFFF), borderRadius: BorderRadius.circular(99)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FadeTransition(opacity: _pulse, child: const Icon(CupertinoIcons.sparkles, size: 14, color: white)),
                        const SizedBox(width: 6),
                        Text(L10n.text('cloudTranslation.benefit.badge'), style: TegnalType.style(12, weight: FontWeight.w700, color: white)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        alignment: Alignment.center,
                        decoration: const BoxDecoration(color: Color(0x38FFFFFF), shape: BoxShape.circle),
                        child: cloudTranslationRankSymbol(rung.kind, size: 22, color: white),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          L10n.text('cloudTranslation.benefit.title', [rung.title]),
                          style: TegnalType.style(22, weight: FontWeight.w700, color: white),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      L10n.text('cloudTranslation.benefit.most', ['${rung.weekly}']),
                      style: TegnalType.style(34, weight: FontWeight.w800, color: white),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _chip(L10n.text('cloudTranslation.benefit.daily', ['${rung.daily}'])),
                      if (baseWeekly > 0 && rung.weekly > baseWeekly) _chip(L10n.text('cloudTranslation.benefit.times', [_times(rung.weekly / baseWeekly)])),
                      if (rung.shared > 0) _chip(L10n.text('cloudTranslation.benefit.shared', ['${rung.shared}'])),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Icon(CupertinoIcons.hourglass, size: 16, color: white),
                      const SizedBox(width: 6),
                      Flexible(child: Text(_endText, style: TegnalType.style(15, weight: FontWeight.w600, color: white))),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    L10n.text('cloudTranslation.benefit.footer', ['$baseWeekly']),
                    style: TegnalType.style(13, color: white.withValues(alpha: 0.9)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _ended(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Container(
      key: const ValueKey('cloudTranslation.benefit.ended'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: FormColors.listRow.resolveFrom(context), borderRadius: BorderRadius.circular(18)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: secondary.withValues(alpha: 0.12), shape: BoxShape.circle),
            child: cloudTranslationRankSymbol(widget.rung.kind, size: 18, color: secondary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(L10n.text('cloudTranslation.benefit.ended'), style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context))),
                const SizedBox(height: 4),
                Text(L10n.text('cloudTranslation.benefit.ended.body', [widget.rung.title]), style: TegnalType.style(15, color: secondary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Every tier and its translation pages (`CloudTranslationRanksView` on iOS): the base everyone keeps, then the
/// limited-time benefits of testers, contributors and admins, with who holds each and the way to the Discord.
class CloudTranslationRanksView extends StatelessWidget {
  const CloudTranslationRanksView({super.key, required this.status});
  final CloudTranslationStatus status;
  static const discord = 'https://discord.gg/DFT9Hm66Gz';

  bool _isMine(CloudTranslationRank rung) =>
      rung.kind == CloudTranslationRankKind.base ? status.rank == null || status.rank == 'review' : rung.rank == status.rank;

  String _period(CloudTranslationRank rung) {
    if (rung.kind == CloudTranslationRankKind.base) return L10n.text('cloudTranslation.ranks.ongoing');
    final last = rung.lastDay;
    return last == null ? L10n.text('cloudTranslation.ranks.limitedNoEnd') : L10n.text('cloudTranslation.ranks.limited', [cloudTranslationDay(last)]);
  }

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    final tint = TegnalColors.tint.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return SettingsPage(
      title: L10n.text('cloudTranslation.ranks'),
      children: [
        FormSection(
          rowColor: row,
          footer: Text(L10n.text('cloudTranslation.ranks.footer')),
          children: [
            for (final rung in status.ranks)
              FormRow(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(
                            colors: rung.kind == CloudTranslationRankKind.base ? [tint, tint] : cloudTranslationRankColors(rung.kind),
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                        ),
                        child: cloudTranslationRankSymbol(rung.kind, size: 18, color: const Color(0xFFFFFFFF)),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(rung.title, style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context))),
                                ),
                                if (_isMine(rung)) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(99)),
                                    child: Text(
                                      L10n.text('cloudTranslation.ranks.mine'),
                                      style: TegnalType.style(11, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(rung.who, style: TegnalType.style(15, color: secondary)),
                            const SizedBox(height: 3),
                            Text(
                              L10n.text('cloudTranslation.rank.pages', ['${rung.weekly}', '${rung.daily}']),
                              style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              _period(rung),
                              style: TegnalType.style(
                                12,
                                weight: FontWeight.w600,
                                color: rung.kind == CloudTranslationRankKind.base ? secondary : CupertinoColors.systemOrange.resolveFrom(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 26),
        FormSection(
          rowColor: row,
          footer: Text(L10n.text('cloudTranslation.ranks.discord.footer')),
          children: [
            SettingsLinkRow(
              key: const ValueKey('cloudTranslation.ranks.discord'),
              title: L10n.text('cloudTranslation.ranks.discord'),
              icon: CupertinoIcons.chat_bubble_2_fill,
              tinted: true,
              chevron: false,
              onTap: () => openExternalLink(discord),
            ),
          ],
        ),
      ],
    );
  }
}

/// The reader's own API key, kept in the device's secure storage: the service (Claude, DeepL, ChatGPT, Gemini, Hugging
/// Face), its key and the model, chosen from the list the service gives for the key each time this opens.
class CloudTranslationKeyView extends StatefulWidget {
  const CloudTranslationKeyView({super.key, required this.keys, this.translator});
  final CloudTranslationKey keys;
  final CloudTranslator? translator;

  @override
  State<CloudTranslationKeyView> createState() => _CloudTranslationKeyViewState();
}

class _CloudTranslationKeyViewState extends State<CloudTranslationKeyView> {
  late CloudTranslationProvider _provider = widget.keys.provider;
  late final _key = TextEditingController(text: widget.keys.apiKey ?? '');
  late final _workspace = TextEditingController(text: widget.keys.workspace ?? '');
  late final _typedModel = TextEditingController(text: widget.keys.modelFor(_provider) ?? '');
  late String _model = widget.keys.modelFor(_provider) ?? '';
  List<CloudTranslationModel> _models = const [];
  bool _loading = false;
  String? _listError;
  Timer? _wait;
  int _generation = 0;

  CloudTranslator get _translator => widget.translator ?? CloudTranslator.shared;

  @override
  void initState() {
    super.initState();
    _key.addListener(_keyChanged);
    _loadModels();
  }

  void _keyChanged() {
    setState(() {});
    // The list is read again when the key changes, after a short wait while it is typed.
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 500), _loadModels);
  }

  Future<void> _loadModels() async {
    final generation = ++_generation;
    final key = _key.text.trim();
    setState(() {
      _listError = null;
      if (_provider == CloudTranslationProvider.deepl || key.isEmpty) _models = const [];
    });
    if (_provider == CloudTranslationProvider.deepl || key.isEmpty) return;
    setState(() => _loading = true);
    try {
      final models = await _translator.models(CloudTranslationOwnKey(provider: _provider, key: key, workspace: _workspace.text.trim()));
      if (!mounted || generation != _generation) return;
      setState(() => _models = models);
    } on CloudTranslationError catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _models = const [];
        _listError = error.detail ?? error.message;
      });
    } finally {
      if (mounted && generation == _generation) setState(() => _loading = false);
    }
  }

  void _choose(CloudTranslationProvider provider) {
    setState(() {
      _provider = provider;
      _key.removeListener(_keyChanged);
      _key.text = widget.keys.apiKeyFor(provider) ?? '';
      _key.addListener(_keyChanged);
      _model = widget.keys.modelFor(provider) ?? '';
      _typedModel.text = _model;
      _models = const [];
    });
    _loadModels();
  }

  String get _chosenModel => _models.isEmpty ? _typedModel.text.trim() : _model;

  @override
  void dispose() {
    _wait?.cancel();
    _key.dispose();
    _workspace.dispose();
    _typedModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    final label = TegnalType.style(17, color: TegnalColors.label.resolveFrom(context));
    final secondary = TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context));
    final modelName = _model.isEmpty
        ? L10n.text('Default')
        : (_models.where((m) => m.id == _model).firstOrNull?.name ?? _model);
    return SettingsPage(
      title: L10n.text('Your API Key'),
      children: [
        FormSection(
          rowColor: row,
          footer: Text(L10n.text(_provider.helpKey)),
          children: [
            SettingsPickerRow<CloudTranslationProvider>(
              key: const ValueKey('cloudTranslation.key.provider'),
              title: L10n.text('Service'),
              options: [for (final provider in CloudTranslationProvider.values) (provider, provider.title)],
              selected: _provider,
              onSelected: _choose,
            ),
            FormRow(
              child: CupertinoTextField.borderless(
                key: const ValueKey('cloudTranslation.key.field'),
                controller: _key,
                placeholder: L10n.text('API Key'),
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                style: label,
                padding: EdgeInsets.zero,
              ),
            ),
            if (_provider == CloudTranslationProvider.anthropic)
              FormRow(
                child: CupertinoTextField.borderless(
                  controller: _workspace,
                  placeholder: L10n.text('Workspace ID (Optional)'),
                  autocorrect: false,
                  enableSuggestions: false,
                  style: label,
                  padding: EdgeInsets.zero,
                ),
              ),
          ],
        ),
        if (_provider != CloudTranslationProvider.deepl) ...[
          const SizedBox(height: 26),
          FormSection(
            rowColor: row,
            header: Text(L10n.text('Model')),
            footer: Text(L10n.text(_provider == CloudTranslationProvider.anthropic ? 'cloudTranslation.model.footer.anthropic' : 'cloudTranslation.model.footer')),
            children: [
              if (_models.isEmpty)
                // No list (no key yet, or the service didn't answer): the model can still be typed.
                FormRow(
                  child: CupertinoTextField.borderless(
                    controller: _typedModel,
                    placeholder: _provider.defaultModel ?? L10n.text('Default'),
                    autocorrect: false,
                    enableSuggestions: false,
                    style: label,
                    padding: EdgeInsets.zero,
                  ),
                )
              else
                SettingsLinkRow(
                  key: const ValueKey('cloudTranslation.key.model'),
                  title: L10n.text('Model'),
                  value: modelName,
                  onTap: () async {
                    final chosen = await Navigator.of(context).push<String>(
                      CupertinoPageRoute(builder: (_) => _CloudTranslationModelList(models: _models, selected: _model)),
                    );
                    if (chosen != null && mounted) setState(() => _model = chosen);
                  },
                ),
              if (_loading)
                FormRow(
                  child: Row(
                    children: [
                      const CupertinoActivityIndicator(),
                      const SizedBox(width: 10),
                      Expanded(child: Text(L10n.text('Loading the latest models…'), style: secondary)),
                    ],
                  ),
                )
              else if (_listError case final error?)
                FormRow(child: Text(L10n.text('The model list couldn’t be loaded: %@', [error]), style: secondary)),
            ],
          ),
        ],
        const SizedBox(height: 26),
        FormSection(
          rowColor: row,
          children: [
            SettingsLinkRow(
              key: const ValueKey('cloudTranslation.key.save'),
              title: L10n.text('Save'),
              tinted: true,
              chevron: false,
              onTap: _key.text.trim().isEmpty
                  ? null
                  : () {
                      widget.keys
                        ..provider = _provider
                        ..setApiKey(_key.text, _provider)
                        ..setModel(_chosenModel, _provider);
                      if (_provider == CloudTranslationProvider.anthropic) widget.keys.workspace = _workspace.text;
                      Navigator.of(context).pop();
                    },
            ),
            if (widget.keys.apiKeyFor(_provider) != null)
              SettingsLinkRow(
                title: L10n.text('Remove Key'),
                destructive: true,
                chevron: false,
                onTap: () {
                  widget.keys
                    ..setApiKey(null, _provider)
                    ..setModel(null, _provider);
                  if (_provider == CloudTranslationProvider.anthropic) widget.keys.workspace = null;
                  Navigator.of(context).pop();
                },
              ),
          ],
        ),
      ],
    );
  }
}

/// The models a key can choose, as `.pickerStyle(.navigationLink)`: Default first, the chosen one checked.
class _CloudTranslationModelList extends StatelessWidget {
  const _CloudTranslationModelList({required this.models, required this.selected});
  final List<CloudTranslationModel> models;
  final String selected;

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    final tint = TegnalColors.tint.resolveFrom(context);
    Widget option(String id, String title) => SettingsLinkRow(
      title: title,
      chevron: false,
      trailing: id == selected ? Icon(CupertinoIcons.checkmark_alt, size: 20, color: tint) : null,
      onTap: () => Navigator.of(context).pop(id),
    );
    return SettingsPage(
      title: L10n.text('Model'),
      children: [
        FormSection(
          rowColor: row,
          children: [
            option('', L10n.text('Default')),
            for (final model in models) option(model.id, model.name == model.id ? model.id : '${model.name} · ${model.id}'),
          ],
        ),
      ],
    );
  }
}

/// Asked once before AI translation first runs (`CloudTranslationConsent`): the page's text goes to the server and to
/// Claude. Resolves true when the reader agrees (and remembers it).
Future<bool> showCloudTranslationConsent(BuildContext context) async {
  if (CloudTranslationConsent.given) return true;
  final agreed = await showCupertinoModalPopup<bool>(context: context, builder: (context) => const CloudTranslationConsent());
  if (agreed == true) CloudTranslationConsent.given = true;
  return agreed == true;
}

class CloudTranslationConsent extends StatelessWidget {
  const CloudTranslationConsent({super.key});

  static bool get given => ReaderPreferences.defaults.boolean(CloudTranslator.consentKey) ?? false;
  static set given(bool value) => ReaderPreferences.defaults.set(CloudTranslator.consentKey, value);

  /// Whether this sheet comes before AI translation: only while pages go to the server (Claude AI Translation on).
  static bool get needed => AITranslationModel.server && CloudTranslationSwitch.isOn && !given;

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Container(
      decoration: BoxDecoration(
        color: CupertinoColors.systemBackground.resolveFrom(context),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      ),
      padding: EdgeInsets.fromLTRB(24, 8, 24, 16 + MediaQuery.paddingOf(context).bottom),
      child: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 5,
              decoration: BoxDecoration(color: CupertinoColors.systemFill.resolveFrom(context), borderRadius: BorderRadius.circular(3)),
            ),
            const SizedBox(height: 24),
            Icon(CupertinoIcons.text_bubble, size: 44, color: tint),
            const SizedBox(height: 16),
            Text(
              L10n.text('AI Translation Uses Claude'),
              textAlign: TextAlign.center,
              style: TegnalType.style(20, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
            ),
            const SizedBox(height: 8),
            Text(
              L10n.text('cloudTranslation.consent.body'),
              textAlign: TextAlign.center,
              style: TegnalType.style(15, color: secondary),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: CupertinoButton.filled(
                key: const ValueKey('cloudTranslation.consent.agree'),
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(L10n.text('Agree and Translate')),
              ),
            ),
            CupertinoButton(
              key: const ValueKey('cloudTranslation.consent.later'),
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(L10n.text('Not Now')),
            ),
          ],
        ),
      ),
    );
  }
}

/// A small capsule over the page, like Retry Translation.
class _ReaderTranslationCapsule extends StatelessWidget {
  const _ReaderTranslationCapsule({super.key, required this.icon, required this.label, required this.onPressed, this.small = false});
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool small;

  @override
  Widget build(BuildContext context) {
    const white = Color(0xFFFFFFFF);
    return CupertinoButton(
      padding: EdgeInsets.zero,
      minimumSize: const Size(44, 44),
      onPressed: onPressed,
      child: DecoratedBox(
        decoration: ShapeDecoration(color: Color(small ? 0x99000000 : 0xBF000000), shape: const StadiumBorder()),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: small ? 10 : 12, vertical: small ? 6 : 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: small ? 12 : 14, color: white),
              const SizedBox(width: 6),
              Text(
                label,
                style: TegnalType.style(small ? 12 : 13, weight: FontWeight.w600, color: white),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// On a translated page instead of Retry Translation (a page is translated once): reports the page's shared translation.
class ReaderTranslationReportButton extends StatelessWidget {
  const ReaderTranslationReportButton({super.key, required this.reported, required this.report});
  final bool reported;
  final ValueChanged<CloudTranslationReport> report;

  @override
  Widget build(BuildContext context) => _ReaderTranslationCapsule(
    key: const ValueKey('reader.translation.report'),
    small: true,
    icon: reported ? CupertinoIcons.checkmark : CupertinoIcons.exclamationmark_bubble,
    label: L10n.text(reported ? 'Reported' : 'Report'),
    onPressed: reported
        ? null
        : () async {
            final kind = await showCupertinoModalPopup<CloudTranslationReport>(
              context: context,
              builder: (context) => CupertinoActionSheet(
                actions: [
                  for (final kind in CloudTranslationReport.values)
                    CupertinoActionSheetAction(
                      key: ValueKey('reader.translation.report.${kind.name}'),
                      onPressed: () => Navigator.of(context).pop(kind),
                      child: Text(kind.title),
                    ),
                ],
                cancelButton: CupertinoActionSheetAction(isDefaultAction: true, onPressed: () => Navigator.of(context).pop(), child: Text(L10n.text('Cancel'))),
              ),
            );
            if (kind != null) report(kind);
          },
  );
}
