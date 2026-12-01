import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../app/app_lock.dart';
import '../../core/content/encrypted_hello_fetcher.dart' show FilteredNetworkFetcher;
import '../../core/content/manga_urls.dart';
import '../../core/support/l10n.dart';
import '../../core/support/network_bypass.dart';
import '../../core/support/privacy_settings.dart';
import '../design/alert_dialog.dart';
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import 'settings_page.dart';
import 'settings_rows.dart';

/// `PrivacySecurityView`.
class PrivacySecurityView extends StatefulWidget {
  const PrivacySecurityView({super.key});

  @override
  State<PrivacySecurityView> createState() => _PrivacySecurityViewState();
}

class _PrivacySecurityViewState extends State<PrivacySecurityView> {
  bool? _canLock;

  @override
  void initState() {
    super.initState();
    AppLock.canAuthenticate().then((value) {
      if (mounted) setState(() => _canLock = value);
    });
  }

  void _set(String key, Object value) {
    ContentPreferences.defaults.set(key, value);
    setState(() {});
  }

  Future<void> _setLock(bool on) async {
    // Turning the lock on proves the person can pass it first.
    if (on && !await AppLock.authenticate()) return;
    _set(PrivacySettings.appLockKey, on);
  }

  String _lockAfterTitle(int seconds) => switch (seconds) {
    0 => L10n.text('Immediately'),
    60 => L10n.text('After 1 Minute'),
    300 => L10n.text('After 5 Minutes'),
    _ => L10n.text('After 15 Minutes'),
  };

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    final canLock = _canLock ?? false;
    return SettingsPage(
      title: L10n.text('Privacy & Security'),
      children: [
        FormSection(
          rowColor: row,
          footer: Text(
            L10n.text(
              'While on, works you open, searches and viewing time aren’t recorded, and nothing is learned for recommendations. Works you save still go to your library.',
            ),
          ),
          children: [
            SettingsToggleRow(
              title: L10n.text('Incognito Mode'),
              value: PrivacySettings.isIncognito,
              onChanged: (value) => setState(() => PrivacySettings.setIncognito(value)),
            ),
          ],
        ),
        if (AppLock.isAvailable) ...[
          settingsSectionGap,
          FormSection(
            rowColor: row,
            footer: Text(L10n.text('Screenshots and screen recordings show a blank screen. The app switcher always shows the cover instead of your library.')),
            children: [
              SettingsToggleRow(
                title: L10n.text('Block Screenshots and Recording'),
                value: PrivacySettings.protectsScreen,
                onChanged: (value) {
                  _set(PrivacySettings.screenProtectionKey, value);
                  AppLock.applyScreenProtection();
                },
              ),
            ],
          ),
          settingsSectionGap,
          FormSection(
            rowColor: row,
            header: Text(L10n.text('App Lock')),
            footer: Text(
              L10n.text(
                _canLock == false
                    ? 'Set up a screen lock on this device to use App Lock.'
                    : 'Asks for your fingerprint, face or screen lock when TEGNAL opens or comes back.',
              ),
            ),
            children: [
              SettingsToggleRow(
                title: L10n.text('Lock TEGNAL'),
                value: PrivacySettings.locksApp && canLock,
                onChanged: canLock ? _setLock : null,
              ),
              if (PrivacySettings.locksApp && canLock)
                SettingsPickerRow<int>(
                  title: L10n.text('Lock After'),
                  options: [for (final seconds in PrivacySettings.lockAfterChoices) (seconds, _lockAfterTitle(seconds))],
                  selected: PrivacySettings.lockAfter,
                  onSelected: (value) => _set(PrivacySettings.lockAfterKey, value),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

/// `NetworkSettingsView`: the in-app block bypass, this update's headline, on a page of its own
/// under Privacy & Security, opened by the white rhino that charges through what the network blocks.
class NetworkSettingsView extends StatefulWidget {
  const NetworkSettingsView({super.key});

  @override
  State<NetworkSettingsView> createState() => _NetworkSettingsViewState();
}

class _NetworkSettingsViewState extends State<NetworkSettingsView> {
  void _set(String key, Object value) {
    ContentPreferences.defaults.set(key, value);
    setState(() {});
  }

  /// Every website goes back to its usual route and any pause ends, without turning the bypass off.
  Future<void> _resetRoutes() async {
    FilteredNetworkFetcher.routed?.forgetAll();
    SiteCooldown.shared.clearAll();
    await showCupertinoDialog<void>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('network.reset.done')),
        actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('OK')))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    return SettingsPage(
      title: L10n.text('Network'),
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: ClipRRect(borderRadius: BorderRadius.all(Radius.circular(26)), child: ExcludeSemantics(child: NetworkRhinoHero())),
        ),
        settingsSectionGap,
        FormSection(
          rowColor: row,
          footer: Text(
            '${L10n.text('Reaches websites the network blocks by name without a separate VPN or bypass app. The start of each connection is sent in pieces and addresses are looked up over encrypted DNS. Websites are still verified as usual.')}\n\n${L10n.text('network.reset.footer')}',
          ),
          children: [
            SettingsToggleRow(
              title: L10n.text('Bypass Network Filtering'),
              value: NetworkBypass.isOn,
              onChanged: (value) {
                ContentPreferences.defaults.set(NetworkBypass.key, value);
                unawaited(NetworkBypass.applyStored().then((_) => mounted ? setState(() {}) : null));
                setState(() {});
              },
            ),
            Semantics(
              identifier: 'privacy.resetRoutes',
              button: true,
              child: FormRow(
                onTap: _resetRoutes,
                child: Text(L10n.text('network.reset.title'), style: TextStyle(color: TegnalColors.tint.resolveFrom(context))),
              ),
            ),
          ],
        ),
        settingsSectionGap,
        FormSection(
          rowColor: row,
          footer: Text(
            L10n.text(
              'Looks up website addresses over an encrypted connection, so the network can’t see or change them. Auto uses it only where Bypass Network Filtering needs it.',
            ),
          ),
          children: [
            SettingsPickerRow<EncryptedDNS>(
              title: L10n.text('Encrypted DNS'),
              options: [for (final choice in EncryptedDNS.choices) (choice, choice.title)],
              selected: EncryptedDNS.current,
              onSelected: (value) => _set(PrivacySettings.encryptedDNSKey, value.name),
            ),
          ],
        ),
      ],
    );
  }
}

/// `NetworkRhinoHero`: an abstract rhino head in profile, white on purple, horn first, with the
/// pieces of a connection streaming past it.
class NetworkRhinoHero extends StatelessWidget {
  const NetworkRhinoHero({super.key});

  static const top = Color(0xFF9A6BFF), bottom = Color(0xFF5A2AD6);

  @override
  Widget build(BuildContext context) => const SizedBox(
    height: 200,
    width: double.infinity,
    child: DecoratedBox(
      decoration: BoxDecoration(gradient: LinearGradient(colors: [top, bottom], begin: Alignment.topLeft, end: Alignment.bottomRight)),
      child: CustomPaint(painter: _RhinoPainter()),
    ),
  );
}

class _RhinoPainter extends CustomPainter {
  const _RhinoPainter();

  /// The head facing left, in a 120-point box: snout, the great curved horn, the small one, the
  /// brow, the ear and the neck running off the bottom; eye, nostril and inner ear cut out.
  static Path head() {
    final p = Path()..fillType = PathFillType.evenOdd;
    p.moveTo(10, 82);
    void c(double x1, double y1, double x2, double y2, double x, double y) => p.cubicTo(x1, y1, x2, y2, x, y);
    c(6, 74, 8, 64, 18, 58);
    c(10, 40, 14, 18, 28, 2);
    c(30, 22, 36, 40, 44, 52);
    c(48, 48, 51, 46, 55, 45);
    c(55, 38, 57, 32, 62, 26);
    c(65, 32, 67, 38, 67, 44);
    c(75, 42, 82, 40, 88, 36);
    c(88, 24, 93, 14, 102, 8);
    c(105, 18, 104, 28, 100, 38);
    c(112, 44, 120, 60, 120, 80);
    p
      ..lineTo(120, 140)
      ..lineTo(64, 140)
      ..lineTo(64, 120);
    c(64, 108, 50, 96, 36, 96);
    c(24, 96, 14, 92, 10, 82);
    p
      ..close()
      ..addOval(const Rect.fromLTWH(67.5, 57.5, 9, 9))
      ..addOval(const Rect.fromLTWH(15.5, 71.5, 5, 5))
      ..moveTo(95, 32);
    c(95, 26, 97, 20, 100, 15);
    c(101, 22, 100, 28, 98, 34);
    return p..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Drawn in a 360 × 200 frame, centred and scaled to fit the height.
    final scale = size.height / 200;
    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..translate(size.width / 2 - 180 * scale, 0)
      ..scale(scale);
    final trail = Paint()..color = const Color(0x38FFFFFF);
    for (final (x, y, width) in const [(56.0, 62.0, 40.0), (34.0, 86.0, 56.0), (62.0, 110.0, 26.0), (40.0, 134.0, 36.0)]) {
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, width, 6), const Radius.circular(3)), trail);
    }
    canvas
      ..translate(112, 34)
      ..scale(1.45)
      ..drawPath(head(), Paint()..color = const Color(0xFFFFFFFF))
      ..restore();
  }

  @override
  bool shouldRepaint(_RhinoPainter oldDelegate) => false;
}
