import 'package:flutter/foundation.dart' show VoidCallback;

import '../../core/chat/chat_store.dart';
import '../../core/content/content_environment.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../booru/booru_common.dart' show BooruContext;

/// What the Settings Assistant's controls read and change: the same stores the Settings screens use, and the steps
/// those screens take after a change (the app restyles for a theme, reloads its strings for a language). iOS passes its
/// `AppEnvironment`; Android keeps these apart.
class SettingsEnvironment {
  SettingsEnvironment({required this.content, this.booru, this.appearanceChanged, this.languageChanged, this.chat});

  /// Comics mode's library options, and the app's standard preferences ([ContentEnvironment.browserPreferences]).
  final ContentEnvironment content;

  /// Image and video mode's own options and Safe Mode; null where it is not at hand (Safe Mode then stays page-only).
  final BooruContext? booru;

  /// After a theme change: the app restyles (`AppState.appearanceChanged`).
  final VoidCallback? appearanceChanged;

  /// After the app language changed: its strings load again and the app redraws.
  final Future<void> Function()? languageChanged;

  /// The chat store the assistant asks through and whose credits it shows; null for the app's ([ChatStore.shared]).
  final ChatStore Function()? chat;

  /// The app's standard preferences, where the Settings screens keep the theme, the language and comics' options.
  Preferences get browser => content.browserPreferences;

  /// Image and video mode's appearance and lists: [BooruContext.preferences], the same store in the app.
  Preferences get booruBrowser => booru?.preferences ?? browser;

  /// The store the assistant asks through and whose credits the card shows: the given one, or the app's. Making it
  /// only reads what is saved on the device (credits included); nothing is sent until a request is asked.
  ChatStore get chatStore => chat?.call() ?? ChatStore.shared;
}

enum SettingsControlKind { toggle, choice, number, tags }

/// `SettingsControl`: how the assistant may change a setting. Every value is text: "on"/"off", an option, a number or tags.
class SettingsControl {
  const SettingsControl({
    required this.kind,
    required this.get,
    required this.set,
    this.options = const [],
    this.lower = 0,
    this.upper = 0,
    this.modelNames = const {},
  });

  final SettingsControlKind kind;

  /// A choice's options: the stored value and its title on screen.
  final List<(String value, String title)> options;

  /// A number's range, both ends included.
  final int lower, upper;
  final String Function(SettingsEnvironment env) get;
  final void Function(SettingsEnvironment env, String value) set;

  /// Names the assistant sees instead of stored values that would mislead it, by stored value.
  final Map<String, String> modelNames;

  SettingsControl named(Map<String, String> names) =>
      SettingsControl(kind: kind, get: get, set: set, options: options, lower: lower, upper: upper, modelNames: names);

  String modelName(String value) => modelNames[value] ?? value;

  /// The value in the form [set] takes, or null when it is not one this setting allows.
  String? normalized(String raw) {
    final text = raw.trim();
    switch (kind) {
      case SettingsControlKind.toggle:
        return switch (text.toLowerCase()) {
          'on' || 'true' || 'yes' || '1' => 'on',
          'off' || 'false' || 'no' || '0' => 'off',
          _ => null,
        };
      case SettingsControlKind.choice:
        final lowered = text.toLowerCase();
        for (final (value, _) in options) {
          if (value.toLowerCase() == lowered || modelName(value).toLowerCase() == lowered) return value;
        }
        return null;
      case SettingsControlKind.number:
        final number = int.tryParse(text);
        if (number == null || number < lower || number > upper) return null;
        return '$number';
      case SettingsControlKind.tags:
        final list = tags(text);
        return list.isEmpty ? null : list.join(' ');
    }
  }

  /// A value as the screen shows it.
  String display(String value) => switch (kind) {
    SettingsControlKind.toggle => L10n.text(value == 'on' ? 'settings.value.on' : 'settings.value.off'),
    SettingsControlKind.choice => options.where((option) => option.$1 == value).firstOrNull?.$2 ?? value,
    SettingsControlKind.number || SettingsControlKind.tags => value,
  };

  /// Tags in a space-separated list (commas too), without the minus a person may type before an excluded one.
  static List<String> tags(String text) =>
      text.split(RegExp(r'[\s,]+')).map((tag) => tag.replaceAll(RegExp(r'^-+|-+$'), '')).where((tag) => tag.isNotEmpty).toList();

  // MARK: Builders

  static String _onOff(bool value) => value ? 'on' : 'off';

  /// A switch read and written through the given functions.
  static SettingsControl toggle(bool Function(SettingsEnvironment env) read, void Function(SettingsEnvironment env, bool value) write) =>
      SettingsControl(kind: SettingsControlKind.toggle, get: (env) => _onOff(read(env)), set: (env, value) => write(env, value == 'on'));

  /// A switch kept under [key] in [store], [standard] until set; [after] runs once it is stored.
  static SettingsControl stored(Preferences Function(SettingsEnvironment env) store, String key, {required bool standard, void Function(SettingsEnvironment env)? after}) =>
      toggle((env) => store(env).boolean(key) ?? standard, (env, value) {
        store(env).set(key, value);
        after?.call(env);
      });

  /// One of [options], read and written through the given functions.
  static SettingsControl choice(
    List<(String, String)> options,
    String Function(SettingsEnvironment env) read,
    void Function(SettingsEnvironment env, String value) write,
  ) => SettingsControl(kind: SettingsControlKind.choice, options: options, get: read, set: write);

  /// One of [options] kept as text under [key] in [store].
  static SettingsControl storedChoice(
    Preferences Function(SettingsEnvironment env) store,
    String key, {
    required String standard,
    required List<(String, String)> options,
    void Function(SettingsEnvironment env)? after,
  }) => choice(options, (env) => store(env).string(key) ?? standard, (env, value) {
    store(env).set(key, value);
    after?.call(env);
  });

  /// One of [options], numbers kept as numbers, read and written through the given functions.
  static SettingsControl intChoice(
    List<(int, String)> options,
    int Function(SettingsEnvironment env) read,
    void Function(SettingsEnvironment env, int value) write,
  ) => choice([for (final (value, title) in options) ('$value', title)], (env) => '${read(env)}', (env, value) {
    if (int.tryParse(value) case final number?) write(env, number);
  });

  /// One of [options] kept as a number under [key] in [store].
  static SettingsControl storedIntChoice(
    Preferences Function(SettingsEnvironment env) store,
    String key, {
    required int standard,
    required List<(int, String)> options,
    void Function(SettingsEnvironment env)? after,
  }) => intChoice(options, (env) => store(env).integerOrNull(key) ?? standard, (env, value) {
    store(env).set(key, value);
    after?.call(env);
  });

  /// A whole number from [lower] to [upper].
  static SettingsControl number(
    int lower,
    int upper,
    int Function(SettingsEnvironment env) read,
    void Function(SettingsEnvironment env, int value) write,
  ) => SettingsControl(
    kind: SettingsControlKind.number,
    lower: lower,
    upper: upper,
    get: (env) => '${read(env)}',
    set: (env, value) => write(env, int.tryParse(value) ?? lower),
  );

  /// Adds tags to a space-separated list, or removes them from it.
  static SettingsControl tagList(String Function(SettingsEnvironment env) read, void Function(SettingsEnvironment env, String value) write, {required bool adding}) =>
      SettingsControl(
        kind: SettingsControlKind.tags,
        get: read,
        set: (env, value) {
          final list = tags(read(env));
          for (final tag in tags(value)) {
            if (adding) {
              if (!list.contains(tag)) list.add(tag);
            } else {
              list.removeWhere((one) => one == tag);
            }
          }
          write(env, list.join(' '));
        },
      );
}
