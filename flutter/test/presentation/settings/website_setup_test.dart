// Mirrors the iOS WebsiteConnectionEditor's Mode and Type rows (BooruSettingsView.swift).
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/content/manga_urls.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/navigation/app_state.dart';
import 'package:tegnal/presentation/settings/website_setup.dart';

import '../../core/content/content_test_support.dart';

void main() {
  late ContentEnvironment content;
  late AppState state;

  Future<void> open(WidgetTester tester) async {
    // Wide enough for the test font's square glyphs.
    tester.view.physicalSize = const Size(1800, 2622);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    resetContent();
    content = ContentEnvironment.fixture(preferences: MemoryPreferences());
    state = AppState(mode: AppMode.booru);
    await tester.pumpWidget(
      CupertinoApp(
        home: WebsiteConnectionEditor(content: content, state: state),
      ),
    );
  }

  Future<void> enter(WidgetTester tester, String address) async {
    await tester.enterText(find.byType(CupertinoTextField).first, address);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  }

  String value(WidgetTester tester, String key) {
    final texts = tester.widgetList<Text>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Text))).map((text) => text.data).toList();
    return texts.last ?? '';
  }

  testWidgets('a comics website shows its mode and the kind it was recognized as; a picked kind is kept', (tester) async {
    await open(tester);
    expect(value(tester, 'website.mode'), 'Select');
    expect(find.byKey(const ValueKey('website.type')), findsNothing);
    await enter(tester, 'catalog.example');
    expect(value(tester, 'website.mode'), 'Comics');
    expect(value(tester, 'website.type'), '${L10n.text('Automatic')} · Document');

    await tester.tap(find.byKey(const ValueKey('website.type')));
    await tester.pumpAndSettle();
    for (final kind in ['Indexed', 'Document', 'Keyed', 'Paged']) {
      expect(find.text(kind), findsOneWidget, reason: kind);
    }
    await tester.tap(find.text('Paged'));
    await tester.pumpAndSettle();
    expect(value(tester, 'website.type'), 'Paged');

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(ComicSites.expectedKind('catalog.example'), MangaBackend.paged);
    expect(state.mode, AppMode.manga);
  });

  testWidgets('another mode lists its own types, and a new address follows detection again', (tester) async {
    await open(tester);
    await enter(tester, 'video.example');
    expect(value(tester, 'website.mode'), 'Videos');
    expect(value(tester, 'website.type'), 'Tube');

    await tester.tap(find.byKey(const ValueKey('website.mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Images'));
    await tester.pumpAndSettle();
    expect(value(tester, 'website.mode'), 'Images');
    expect(value(tester, 'booru.serverEngine'), 'Select');
    await tester.tap(find.byKey(const ValueKey('booru.serverEngine')));
    await tester.pumpAndSettle();
    for (final engine in ['Dan', 'Gel', 'old Gel', 'Moe']) {
      expect(find.text(engine), findsOneWidget, reason: engine);
    }
    await tester.tap(find.text('Moe'));
    await tester.pumpAndSettle();
    expect(value(tester, 'booru.serverEngine'), 'Moe');

    await enter(tester, 'catalog.example');
    expect(value(tester, 'website.mode'), 'Comics', reason: 'Changing the address drops what was picked');
  });
}
