import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/manga_urls.dart' show ContentPreferences;
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/feed_title_translation.dart';
import 'package:tegnal/presentation/content/gallery_detail_view.dart' show GalleryDetailHeading;
import 'package:tegnal/presentation/content/image_translation.dart' show TranslationLanguage;

void main() {
  test('titles asked together go in one batch, and a kept translation answers at once', () async {
    final calls = <List<String>>[];
    final translator = FeedTitleTranslator(
      platform: (texts, target) async {
        calls.add(texts);
        return [for (final text in texts) text == '같은 제목' ? text : '$target:$text'];
      },
    );
    final first = translator.translate('夏の思い出', 'ko');
    final second = translator.translate('  Summer Memories ', 'ko');
    final again = translator.translate('夏の思い出', 'ko');
    final same = translator.translate('같은 제목', 'ko');
    expect(await first, 'ko:夏の思い出');
    expect(await second, 'ko:Summer Memories');
    expect(await again, 'ko:夏の思い出');
    expect(await same, isNull, reason: 'a title that comes back unchanged stays as it is');
    expect(calls, [
      ['夏の思い出', 'Summer Memories', '같은 제목'],
    ], reason: 'one batch, each title once');
    expect(translator.cached('夏の思い出', 'ko'), 'ko:夏の思い出');
    expect(translator.cached('夏の思い出', 'ja'), isNull, reason: 'kept per target language');
    expect(await translator.translate('夏の思い出', 'ko'), 'ko:夏の思い出');
    expect(calls, hasLength(1), reason: 'a kept translation is not asked again');
  });

  test('a card that scrolls away before its batch starts is dropped from it', () async {
    final calls = <List<String>>[];
    final translator = FeedTitleTranslator(
      platform: (texts, target) async {
        calls.add(texts);
        return [for (final text in texts) 'x$text'];
      },
    );
    final gone = translator.translate('A', 'ko');
    final kept = translator.translate('B', 'ko');
    translator.cancel('A', 'ko');
    expect(await gone, isNull);
    expect(await kept, 'xB');
    expect(calls, [
      ['B'],
    ]);
    expect(translator.waiting, 0);
  });

  test('a failing platform leaves titles as they are', () async {
    final translator = FeedTitleTranslator(platform: (texts, target) async => throw Exception('no model'));
    expect(await translator.translate('夏の思い出', 'ko'), isNull);
    expect(translator.cached('夏の思い出', 'ko'), isNull);
  });

  test('each library has its own switch and language: comics off by default, video on', () {
    final store = MemoryPreferences({'reader.translationLanguage': 'ko', FeedTitleTranslation.videoLanguageKey: 'ja'});
    expect(FeedTitleTranslation.target(video: false, defaults: store), isNull, reason: 'comics: off until turned on');
    expect(FeedTitleTranslation.target(video: true, defaults: store), 'ja', reason: 'video: on by default, in its own language');
    store.set(FeedTitleTranslation.comicsKey, true);
    expect(FeedTitleTranslation.target(video: false, defaults: store), 'ko');
    store.set(FeedTitleTranslation.videoKey, false);
    expect(FeedTitleTranslation.target(video: true, defaults: store), isNull, reason: 'video has its own switch');
    expect(FeedTitleTranslation.languageKey(video: true), isNot(TranslationLanguage.key), reason: 'not image mode’s language');
  });

  testWidgets('a card shows the original until its translation arrives', (tester) async {
    final previous = FeedTitleTranslation.translator;
    addTearDown(() => FeedTitleTranslation.translator = previous);
    FeedTitleTranslation.translator = FeedTitleTranslator(platform: (texts, target) async => [for (final text in texts) '번역:$text']);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FeedTitleBuilder(title: '夏の思い出', video: false, builder: (context, title) => Text(title)),
      ),
    );
    // Off by default: the original stays and nothing is asked.
    expect(find.text('夏の思い出'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('夏の思い出'), findsOneWidget);
  });

  testWidgets('turned on, a card swaps in its translation and follows the switch', (tester) async {
    final previous = FeedTitleTranslation.translator, defaults = ContentPreferences.defaults;
    addTearDown(() {
      FeedTitleTranslation.translator = previous;
      ContentPreferences.defaults = defaults;
    });
    ContentPreferences.defaults = MemoryPreferences({FeedTitleTranslation.comicsKey: true, 'reader.translationLanguage': 'ko'});
    FeedTitleTranslation.translator = FeedTitleTranslator(platform: (texts, target) async => [for (final text in texts) '$target:$text']);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FeedTitleBuilder(title: '夏の思い出', video: false, builder: (context, title) => Text(title)),
      ),
    );
    expect(find.text('夏の思い出'), findsOneWidget, reason: 'the original until the batch is back');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('ko:夏の思い出'), findsOneWidget);
    ContentPreferences.defaults.set(FeedTitleTranslation.comicsKey, false);
    FeedTitleTranslation.changed();
    await tester.pump();
    expect(find.text('夏の思い出'), findsOneWidget, reason: 'off again: the original');
  });

  testWidgets('work information shows the translated title, and a tap shows the original', (tester) async {
    final previous = FeedTitleTranslation.translator, defaults = ContentPreferences.defaults;
    addTearDown(() {
      FeedTitleTranslation.translator = previous;
      ContentPreferences.defaults = defaults;
    });
    ContentPreferences.defaults = MemoryPreferences({FeedTitleTranslation.comicsKey: true, 'reader.translationLanguage': 'ko'});
    FeedTitleTranslation.translator = FeedTitleTranslator(platform: (texts, target) async => [for (final text in texts) '여름의 추억']);
    await tester.pumpWidget(
      const CupertinoApp(home: CupertinoPageScaffold(child: GalleryDetailHeading(title: '夏の思い出', metadata: 'Japanese'))),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('여름의 추억'), findsOneWidget);
    await tester.tap(find.byKey(const Key('content.detail.title')));
    await tester.pump();
    expect(find.text('夏の思い出'), findsOneWidget, reason: 'a tap shows the original');
    await tester.tap(find.byKey(const Key('content.detail.title')));
    await tester.pump();
    expect(find.text('여름의 추억'), findsOneWidget, reason: 'and again the translation');
  });
}
