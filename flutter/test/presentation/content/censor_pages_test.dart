// Censor in Comics Mode, from native-ios/TEGNALTests/CensorTests.swift (CensorModesTests): page keys and the reader never
// handing out an original page while Censor is on.
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/censor/censor_models.dart';
import 'package:tegnal/core/censor/censor_settings.dart';
import 'package:tegnal/core/content/fixture_content_source.dart';
import 'package:tegnal/core/content/gallery_content.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/page_image_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const page = GalleryPage(hash: 'censor-page', name: '1.png', width: 800, height: 1200, hasAVIF: false);
  CensorState? previousState;
  CensorModelStore? previousModels;

  setUp(() {
    previousState = CensorState.shared;
    previousModels = CensorModelStore.shared;
    // No model is installed: nothing can be checked.
    CensorModelStore.shared = null;
  });

  tearDown(() {
    CensorState.shared = previousState;
    CensorModelStore.shared = previousModels;
  });

  test('the page key follows the page, the work and the recipe', () {
    final settings = CensorSettings(enabled: true);
    final key = PageImageStore.censorKey(hash: 'a', galleryID: 1, settings: settings);
    expect(PageImageStore.censorKey(hash: 'a', galleryID: 1, settings: settings), key);
    expect(PageImageStore.censorKey(hash: 'b', galleryID: 1, settings: settings), isNot(key));
    expect(PageImageStore.censorKey(hash: 'a', galleryID: 2, settings: settings), isNot(key));
    final other = CensorSettings(enabled: true, selection: CensorPreset.customID, custom: const CensorRecipe([]));
    expect(
      PageImageStore.censorKey(hash: 'a', galleryID: 1, settings: other),
      isNot(key),
      reason: 'a new recipe covers the page again',
    );
  });

  testWidgets('the reader never hands out the original page while Censor is on', (tester) async {
    await tester.runAsync(() async {
      final store = PageImageStore(source: FixtureContentSource(), diskCapacity: 0);
      final original = await store.load(page, galleryID: 7);
      final censor = CensorSettings(enabled: true);
      final key = PageImageStore.censorKey(hash: page.hash, galleryID: 7, settings: censor);

      final shown = ReaderPageImage.cached(page.hash, store, galleryID: 7, censor: censor)!;
      expect(identical(shown.image, original), isFalse, reason: 'only a veil shows until the page is covered');
      expect(shown.image.width, lessThanOrEqualTo(24), reason: 'the veil keeps only the colors');
      expect(shown.fullResolution, isFalse);
      expect(shown.veiled, isTrue);
      expect(shown.censor, key);
      expect(shown.satisfies(page.hash, censor: key), isFalse, reason: 'the veil waits for the covered page');
      expect(shown.size.width, original.width.toDouble(), reason: 'the veil keeps the page size');
      expect(shown.size.height, original.height.toDouble());

      final plain = ReaderPageImage.cached(page.hash, store)!;
      expect(identical(plain.image, original), isTrue);
      expect(plain.satisfies(page.hash), isTrue);
      expect(plain.satisfies(page.hash, censor: key), isFalse, reason: 'an original never counts as covered');
      expect(identical(ReaderPageImage.cached(page.hash, store, galleryID: 7, censor: CensorSettings())!.image, original), isTrue);

      // Without a model nothing can be checked: the page stays veiled, never shown as it is.
      await expectLater(store.censored(page, galleryID: 7, settings: censor), throwsA(CensorError.modelMissing));
      expect(store.cachedCensored(hash: page.hash, galleryID: 7, settings: censor), isNull);

      // Translation and text recognition read what the reader shows: with Censor on, never the original bytes.
      CensorState.shared = CensorState(MemoryPreferences({CensorSettings.enabledKey: true}));
      await expectLater(store.displayedData(page, galleryID: 7), throwsA(CensorError.modelMissing));
      CensorState.shared = CensorState(MemoryPreferences());
      expect(await store.displayedData(page, galleryID: 7), await store.data(page, galleryID: 7));
    });
  });
}
