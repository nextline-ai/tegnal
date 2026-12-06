import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/gallery_list_math.dart';

Uint8List file(Iterable<int> ids) {
  final list = ids.toList();
  final data = ByteData(list.length * 4);
  for (var index = 0; index < list.length; index++) {
    data.setUint32(index * 4, list[index]);
  }
  return data.buffer.asUint8List();
}

void main() {
  test('terms are intersected, a term of several lists is their union, exclusions leave, newest first', () {
    final result = GalleryListMath.combineNow(
      included: [
        [file([9, 7, 5, 3, 1])],
        [file([9, 5]), file([8, 3, 3])],
      ],
      excluded: [file([5])],
    );
    expect(result, [9, 3]);
  });

  test('a ranking gives its own order, each work once', () {
    final result = GalleryListMath.combineNow(
      included: [
        [file([9, 7, 5, 3, 1])],
      ],
      ranking: file([3, 100, 9, 3, 1]),
    );
    expect(result, [3, 9, 1]);
  });

  test('something that is not a list file is told apart', () {
    expect(GalleryListMath.combineNow(included: [[Uint8List(3)]]), isNull);
    expect(GalleryListMath.combineNow(included: [[file([4, 0])]]), isNull);
    expect(GalleryListMath.combineNow(included: [[Uint8List(0)]]), isEmpty);
  });

  test('large lists give the same answer from another thread as sets do', () async {
    final random = Random(7);
    List<int> some(int count) => [for (var index = 0; index < count; index++) 1 + random.nextInt(400000)];
    final a = some(200000), b = some(150000), c = some(90000), gone = some(20000), order = some(300000);
    final expected = a.toSet().intersection({...b, ...c}).difference(gone.toSet());
    final newest = await GalleryListMath.combine(
      included: [
        [file(a)],
        [file(b), file(c)],
      ],
      excluded: [file(gone)],
    );
    expect(newest, expected.toList()..sort((x, y) => y.compareTo(x)));
    final ranked = await GalleryListMath.combine(
      included: [
        [file(a)],
        [file(b), file(c)],
      ],
      excluded: [file(gone)],
      ranking: file(order),
    );
    final seen = <int>{};
    expect(ranked, [for (final id in order) if (expected.contains(id) && seen.add(id)) id]);
  });
}
