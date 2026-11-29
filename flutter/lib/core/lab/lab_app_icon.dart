import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'lab_course.dart';
import 'lab_shop.dart';
import 'lab_store.dart';

/// App icons the shop sells (user, 2026-11-29). Ported from `LabAppIcon.swift`. The artwork is in the app: on Android each is
/// an `activity-alias` of MainActivity with its own adaptive icon (`ic_launcher_<name>`), switched by `AppIconSwitcher.kt`.
/// These first three are stand-ins derived from the default icon (`native-ios/scripts/make_alternate_icons.py`): the same
/// symbol on another fill, to be replaced with drawn artwork under the same names.
///
/// Bought with 보석 like any permanent good (`icon.<name>`, the purchase travels in `lab_records`); once owned it can be chosen,
/// and the default icon can always be chosen again for free. Which icon is shown is this device's own setting.
enum LabAppIcon {
  midnight,
  gold,
  violet;

  /// The shop item that sells it.
  String get item => 'icon.$name';

  static LabAppIcon? named(String? value) => values.where((icon) => icon.name == value).firstOrNull;

  /// Price in 보석: three icons at 100 keep what lasts at 69% of every course's payout (C3 in `docs/features/gem-economy.md`).
  static const price = 100;

  /// The fill from top to bottom and the symbol's colour, as the artwork's.
  ({int top, int bottom, int ink}) get colors => switch (this) {
    midnight => (top: 0xFF2A2F3D, bottom: 0xFF07080C, ink: 0xFFFFFFFF),
    gold => (top: 0xFFFFD36B, bottom: 0xFFE08A00, ink: 0xFF2A1A06),
    violet => (top: 0xFF9A84FF, bottom: 0xFF5B3FD9, ink: 0xFFFFFFFF),
  };

  /// The shop card's colour, light enough to read as the card's kind line.
  String get cardColor => switch (this) {
    midnight => '5A6584',
    gold => 'E08A00',
    violet => '6B4EFF',
  };

  LabText get title => switch (this) {
    midnight => const LabText({'ko': '미드나이트 아이콘', 'en': 'Midnight Icon', 'ja': 'ミッドナイトアイコン'}),
    gold => const LabText({'ko': '골드 아이콘', 'en': 'Gold Icon', 'ja': 'ゴールドアイコン'}),
    violet => const LabText({'ko': '바이올렛 아이콘', 'en': 'Violet Icon', 'ja': 'バイオレットアイコン'}),
  };

  LabText get _summary => switch (this) {
    midnight => const LabText({'ko': '밤하늘처럼 어두운 홈 화면 아이콘', 'en': 'A home screen icon as dark as the night sky', 'ja': '夜空のように暗いホーム画面アイコン'}),
    gold => const LabText({'ko': '보석처럼 빛나는 금빛 아이콘', 'en': 'A golden icon that shines like a gem', 'ja': 'ジェムのように輝く金色のアイコン'}),
    violet => const LabText({'ko': '2D AI 배우기의 보랏빛 아이콘', 'en': 'An icon in Learn 2D AI\'s violet', 'ja': '「2D AIを学ぶ」の紫のアイコン'}),
  };

  static const sectionTitle = LabText({'ko': '앱 아이콘', 'en': 'App Icons', 'ja': 'アプリアイコン'});

  static const _detail = LabText({
    'ko': '홈 화면의 TEGNAL 아이콘을 바꿉니다.\n\n- 한 번 사면 계속 가지며, 다른 기기에서도 산 것으로 보입니다\n- 언제든 기본 아이콘으로 무료로 되돌릴 수 있습니다\n- 아이콘을 바꾸면 시스템이 알림을 한 번 보여 줍니다',
    'en': 'Changes the TEGNAL icon on your home screen.\n\n- Yours for good once bought, on your other devices too\n- Switch back to the default icon at any time, for free\n- The system shows a notice once when the icon changes',
    'ja': 'ホーム画面のTEGNALアイコンを変えます。\n\n- 一度買えばずっと使え、ほかの端末でも購入済みになります\n- いつでも無料でデフォルトのアイコンに戻せます\n- アイコンを変えるとシステムが一度お知らせを表示します',
  });

  /// The item the app sells offline and adds to a list that does not carry it ([LabShop.withAppIcons]).
  LabShopItem get shopItem => LabShopItem(
    id: item,
    kind: 'icon',
    name: title,
    summary: _summary,
    symbol: 'app.badge',
    price: price,
    color: cardColor,
    detail: _detail,
    icon: name,
    scope: 'app',
  );
}

/// The icon on this device's launcher: the default, or one of the icons bought in the shop. On Android the change happens
/// when the app is next left (`AppIconSwitcher.kt`), so [current] is the icon chosen, shown from then on.
class AppIcons extends ChangeNotifier {
  AppIcons({MethodChannel? channel}) : _channel = channel ?? const MethodChannel('work.nextline.tegnal/icon');

  static final AppIcons shared = AppIcons();
  final MethodChannel _channel;

  /// The icon chosen; null for the default.
  LabAppIcon? current;
  bool _read = false;

  /// Android only: other platforms this app runs on (desktop builds) keep their icon.
  bool get supported => !kIsWeb && Platform.isAndroid;

  /// Reads which icon is chosen, once.
  Future<void> load() async {
    if (_read || !supported) return;
    _read = true;
    try {
      final name = await _channel.invokeMethod<String>('current');
      current = LabAppIcon.named(name);
      notifyListeners();
    } on Object {
      // Stays the default.
    }
  }

  /// Chooses an icon, or the default for null. Only an owned icon is chosen; the default needs nothing.
  Future<void> choose(LabAppIcon? icon, {bool Function(String item)? owns}) async {
    if (icon != null && !(owns ?? LabStore.shared.owns)(icon.item)) return;
    if (!supported || icon == current) return;
    try {
      final done = await _channel.invokeMethod<bool>('choose', {'name': icon?.name ?? 'default'});
      if (done ?? false) {
        current = icon;
        notifyListeners();
      }
    } on Object catch (error) {
      debugPrint('AppIcons: $error');
    }
  }

  /// When this install was first made, in seconds since 1970 (resets on reinstall); null where unknown.
  Future<double?> installTime() async {
    if (!supported) return null;
    try {
      final millis = await _channel.invokeMethod<int>('installTime');
      return millis == null || millis <= 0 ? null : millis / 1000;
    } on Object {
      return null;
    }
  }
}
