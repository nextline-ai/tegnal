import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/presentation/settings/settings_home.dart';

void main() {
  tearDown(() {
    L10n.table = const {};
    L10n.language = 'en';
  });

  void useLanguage(String language) {
    L10n.language = language;
    L10n.table = Map<String, String>.from(jsonDecode(File('assets/l10n/$language.json').readAsStringSync()) as Map);
  }

  test('each mode lists every setting once and every page has something to find', () {
    for (final (booru, video) in [(false, false), (true, false), (true, true)]) {
      final items = SettingsCatalog.items(booru: booru, video: video);
      expect(items.map((item) => item.id).toSet().length, items.length);
      expect(
        items.map((item) => item.category).toSet(),
        SettingsCategory.shown(video: video).toSet(),
        reason: 'search finds only this mode\'s pages, video: $video',
      );
    }
    expect(
      {...SettingsCategory.groups.expand((group) => group), SettingsCategory.addons, SettingsCategory.playback, SettingsCategory.usage},
      SettingsCategory.values.toSet(),
      reason: 'Add-ons sits with the website; Video Playback is video mode\'s; Usage is on top in every mode',
    );
    expect(SettingsCategory.groups.first.first, SettingsCategory.browsing, reason: 'what changes the most comes first');
    final group = SettingsCategory.groups.firstWhere((group) => group.contains(SettingsCategory.privacy));
    expect(group.indexOf(SettingsCategory.network), group.indexOf(SettingsCategory.privacy) + 1, reason: 'Network sits right under Privacy & Security');
    final items = SettingsCatalog.items(booru: false);
    expect(items.firstWhere((item) => item.id == 'network.dns').category, SettingsCategory.network);
  });

  test('Strong Network Security has one switch per mode, found by its new name and its old words', () {
    useLanguage('ko');
    final items = SettingsCatalog.items(booru: true);
    final switches = items.where((item) => item.id.startsWith('network.bypass.')).toList();
    expect(switches.map((item) => item.id), ['network.bypass.image', 'network.bypass.comics', 'network.bypass.video']);
    expect(switches.every((item) => item.category == SettingsCategory.network), isTrue);
    expect(switches.first.title.replaceAll('\u2060', ''), '강력한 네트워크 보안 · 이미지 모드', reason: 'Korean keeps words together with word joiners');
    expect(SettingsCatalog.search('강력한 네트워크 보안', items).where((item) => item.id.startsWith('network.bypass.')).length, 3);
    expect(SettingsCatalog.search('bypass', items).any((item) => item.id == 'network.bypass.image'), isTrue, reason: 'the old name still finds it');
    expect(SettingsCatalog.search('strong network security video', items).first.id, 'network.bypass.video', reason: 'English titles match in every language');
    useLanguage('en');
  });

  test('Censor is in every mode\'s settings, since one Censor covers every mode', () {
    for (final booru in [true, false]) {
      final censor = SettingsCatalog.items(booru: booru).where((item) => item.id == 'start.censor');
      expect(censor.single.category, SettingsCategory.start, reason: 'booru: $booru');
    }
  });

  test('the image quality pickers replace the old switches in search', () {
    useLanguage('en');
    final images = SettingsCatalog.items(booru: true);
    expect(images.where((item) => item.id == 'reader.original' || item.id == 'reader.reducedData'), isEmpty);
    for (final word in ['image quality', 'original', 'reduce']) {
      expect(SettingsCatalog.search(word, images).any((item) => item.id == 'reader.imageQuality'), isTrue, reason: word);
    }
    expect(SettingsCatalog.search('thumbnail quality', images).any((item) => item.id == 'appearance.thumbnailQuality'), isTrue);
    expect(SettingsCatalog.items(booru: false).where((item) => item.id == 'reader.imageQuality' || item.id == 'appearance.thumbnailQuality'), isEmpty);
    useLanguage('ko');
    expect(SettingsCatalog.search('화질', SettingsCatalog.items(booru: true)).any((item) => item.id == 'reader.imageQuality'), isTrue);
  });

  test('video mode has its own pages and search list, apart from image mode', () {
    useLanguage('en');
    final video = SettingsCatalog.items(booru: true, video: true), images = SettingsCatalog.items(booru: true);
    for (final id in ['browse.blacklist', 'reader.imageQuality', 'library.downloads', 'taste', 'addons', 'appearance.fitThumbnails', 'appearance.thumbnailQuality']) {
      expect(images.any((item) => item.id == id), isTrue, reason: id);
      expect(video.any((item) => item.id == id), isFalse, reason: 'image mode\'s $id is not in video mode\'s list');
    }
    expect(SettingsCatalog.search('picture in picture', video).first.id, 'playback.pip');
    expect(SettingsCatalog.search('picture in picture', images), isEmpty);
    expect(SettingsCategory.shown(video: true), isNot(contains(SettingsCategory.viewer)));
    expect(SettingsCategory.shown(video: false), isNot(contains(SettingsCategory.playback)));
  });

  test('the viewers\' translation settings and the Claude switch are on Language & Translation', () {
    useLanguage('en');
    final comics = SettingsCatalog.items(booru: false), images = SettingsCatalog.items(booru: true);
    for (final id in ['translation.cloud', 'translation.ai', 'translation.comicText']) {
      expect(comics.firstWhere((item) => item.id == id).category, SettingsCategory.language, reason: id);
      expect(images.firstWhere((item) => item.id == id).category, SettingsCategory.language, reason: id);
    }
    expect(comics.where((item) => item.category == SettingsCategory.viewer && item.id.contains('ranslation')), isEmpty);
    expect(SettingsCatalog.search('claude', comics).map((item) => item.id), contains('translation.cloud'));
    expect(SettingsCatalog.items(booru: true, video: true).any((item) => item.id == 'translation.cloud'), isFalse);
  });

  test('Usage is a page at the top of every mode\'s Settings, and search finds it', () {
    useLanguage('en');
    for (final (booru, video) in [(false, false), (true, false), (true, true)]) {
      expect(SettingsCategory.shown(video: video), contains(SettingsCategory.usage), reason: 'video: $video');
      final items = SettingsCatalog.items(booru: booru, video: video);
      expect(SettingsCatalog.search('screen time', items).first.id, 'usage', reason: 'booru: $booru, video: $video');
      expect(SettingsCatalog.search('streak', items).map((item) => item.id), contains('usage'));
    }
  });

  // SettingsCatalogTests.testGroupWorksByArtistIsFoundAndOnByDefaultInEachMode
  test('Group Works by Artist is on Explore & Search in comics and image mode, not in video mode', () {
    for (final booru in [false, true]) {
      final items = SettingsCatalog.items(booru: booru);
      final item = items.firstWhere((item) => item.id == 'browse.groupsArtists');
      expect(item.category, SettingsCategory.browsing);
      expect(SettingsCatalog.search('group works', items).map((item) => item.id), contains(item.id));
      expect(SettingsCatalog.search('artist', items).map((item) => item.id), contains(item.id));
    }
    for (final booru in [false, true]) {
      final items = SettingsCatalog.items(booru: booru);
      expect(items.firstWhere((item) => item.id == 'browse.groupsUnknownArtists').category, SettingsCategory.browsing);
      expect(SettingsCatalog.search('unknown artist', items).map((item) => item.id), contains('browse.groupsUnknownArtists'));
    }
    expect(SettingsCatalog.items(booru: true, video: true).map((item) => item.id), isNot(contains('browse.groupsArtists')));
    expect(SettingsCatalog.items(booru: true, video: true).map((item) => item.id), isNot(contains('browse.groupsUnknownArtists')));
    useLanguage('ko');
    expect(SettingsCatalog.search('작가별', SettingsCatalog.items(booru: false)).map((item) => item.id), contains('browse.groupsArtists'));
    expect(SettingsCatalog.search('작가 미상', SettingsCatalog.items(booru: false)).map((item) => item.id), contains('browse.groupsUnknownArtists'));
  });

  test('search matches titles, pages and keywords in the app language', () {
    useLanguage('en');
    final comics = SettingsCatalog.items(booru: false);
    expect(SettingsCatalog.search('right to left', comics).first.id, 'reader.rtl');
    expect(SettingsCatalog.search('dark', comics).map((item) => item.id), contains('appearance.theme'));
    expect(SettingsCatalog.search('block', comics).map((item) => item.id), contains('search.hideTags'));
    expect(SettingsCatalog.search('   ', comics), isEmpty);
    expect(SettingsCatalog.search('blacklist', SettingsCatalog.items(booru: true)).map((item) => item.id), contains('browse.blacklist'));

    useLanguage('ko');
    final korean = SettingsCatalog.items(booru: false);
    expect(SettingsCatalog.search('오른쪽', korean).map((item) => item.id), contains('reader.rtl'));
    expect(SettingsCatalog.search('화면테마', korean).map((item) => item.id), contains('appearance.theme'), reason: 'typed without the spaces a title has');
    expect(SettingsCatalog.search('right to left', korean).map((item) => item.id), contains('reader.rtl'), reason: 'English titles match in every language');
  });

  testWidgets('the top level lists pages in groups, and typing shows matching settings', (tester) async {
    useLanguage('en');
    final opened = <SettingsCategory>[];
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      CupertinoApp(
        home: CupertinoPageScaffold(
          child: ListView(
            children: [
              SettingsHome(
                booru: false,
                open: opened.add,
                addonsCount: 2,
                top: const [SizedBox(key: Key('top'), height: 52)],
                leading: const [SizedBox(key: Key('invitation'), height: 44)],
                bottom: const [SizedBox(key: Key('developer'), height: 80)],
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('top')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('invitation'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const Key('settings.search'))).dy),
      reason: 'the community invitation comes first',
    );
    expect(
      tester.getTopLeft(find.byKey(const Key('developer'))).dy,
      greaterThan(tester.getTopLeft(find.byKey(const Key('settings.category.help'))).dy),
      reason: 'the developer section comes last',
    );
    final browsing = tester.getTopLeft(find.byKey(const Key('settings.category.browsing')));
    final viewer = tester.getTopLeft(find.byKey(const Key('settings.category.viewer')));
    expect(browsing.dy, lessThan(viewer.dy));
    expect(find.text('2'), findsOneWidget, reason: 'the add-ons turned on show beside Add-ons');
    expect(
      tester.getTopLeft(find.byKey(const Key('settings.category.addons'))).dy,
      closeTo(tester.getBottomLeft(find.byKey(const Key('top'))).dy, 1),
      reason: 'Add-ons sits right under the website',
    );
    expect(
      tester.getTopLeft(find.byKey(const Key('settings.category.usage'))).dy,
      closeTo(tester.getBottomLeft(find.byKey(const Key('settings.category.addons'))).dy, 1),
      reason: 'Usage sits right under Add-ons, at the top',
    );
    await tester.tap(find.byKey(const Key('settings.category.viewer')));
    expect(opened, [SettingsCategory.viewer]);

    await tester.enterText(find.byKey(const Key('settings.search')), 'right to left');
    await tester.pump();
    expect(find.byKey(const Key('settings.category.browsing')), findsNothing, reason: 'results take the pages’ place');
    expect(find.byKey(const Key('settings.result.reader.rtl')), findsOneWidget);
    await tester.tap(find.byKey(const Key('settings.result.reader.rtl')));
    expect(opened.last, SettingsCategory.viewer);

    await tester.enterText(find.byKey(const Key('settings.search')), 'zzzz');
    await tester.pump();
    expect(find.text('No Matching Settings'), findsOneWidget);
  });
}
