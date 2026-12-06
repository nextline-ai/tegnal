import 'dart:isolate';
import 'dart:typed_data';

/// Putting whole list files together for a search: every term's list, the lists it leaves out, and the order.
///
/// A list file holds each work's number as four bytes, largest first, and a language's list runs past a
/// million works. Turned into sets and intersected on the thread that draws the screen, a search held the
/// screen still for the better part of a second on a mid-range phone. The files stay as the bytes that came,
/// and the work is done on another thread: a mark per work number counts the terms that have it, which is
/// also far less work than sets.
abstract final class GalleryListMath {
  /// Under this many bytes of lists the answer is quicker here than a thread is to start.
  static const inlineLimit = 64 * 1024;

  /// The works every one of [included] has (each term being all of its lists together) and none of [excluded]
  /// has: newest first, or in [ranking]'s order when it is given. Null when a list is not a list file.
  static Future<Uint32List?> combine({required List<List<Uint8List>> included, List<Uint8List> excluded = const [], Uint8List? ranking}) async {
    var size = ranking?.length ?? 0;
    for (final term in included) {
      for (final list in term) {
        size += list.length;
      }
    }
    for (final list in excluded) {
      size += list.length;
    }
    if (size <= inlineLimit) return combineNow(included: included, excluded: excluded, ranking: ranking);
    // The bytes are handed over, not copied value by value, and the answer comes back the same way.
    TransferableTypedData pack(Uint8List bytes) => TransferableTypedData.fromList([bytes]);
    final sentIncluded = [for (final term in included) [for (final list in term) pack(list)]];
    final sentExcluded = [for (final list in excluded) pack(list)];
    final sentRanking = ranking == null ? null : pack(ranking);
    final answer = await Isolate.run(() => _combineSent(sentIncluded, sentExcluded, sentRanking), debugName: 'list search');
    return answer?.materialize().asUint32List();
  }

  static TransferableTypedData? _combineSent(List<List<TransferableTypedData>> included, List<TransferableTypedData> excluded, TransferableTypedData? ranking) {
    Uint8List open(TransferableTypedData sent) => sent.materialize().asUint8List();
    final result = combineNow(
      included: [for (final term in included) [for (final list in term) open(list)]],
      excluded: [for (final list in excluded) open(list)],
      ranking: ranking == null ? null : open(ranking),
    );
    return result == null ? null : TransferableTypedData.fromList([result]);
  }

  static Uint32List? combineNow({required List<List<Uint8List>> included, List<Uint8List> excluded = const [], Uint8List? ranking}) {
    final all = [for (final term in included) ...term, ...excluded, ?ranking];
    var largest = 0;
    for (final list in all) {
      if (list.length % 4 != 0) return null;
      final view = ByteData.sublistView(list);
      for (var offset = 0; offset < list.length; offset += 4) {
        final id = view.getUint32(offset);
        // No work has the number zero: a list with one is something else.
        if (id == 0) return null;
        if (id > largest) largest = id;
      }
    }
    if (included.isEmpty || included.length > 250) return Uint32List(0);
    // A mark per work number: how many terms in a row had it. A work that misses one term stays behind.
    final marks = Uint8List(largest + 1);
    for (var term = 0; term < included.length; term++) {
      for (final list in included[term]) {
        final view = ByteData.sublistView(list);
        for (var offset = 0; offset < list.length; offset += 4) {
          final id = view.getUint32(offset);
          if (marks[id] == term) marks[id] = term + 1;
        }
      }
    }
    for (final list in excluded) {
      final view = ByteData.sublistView(list);
      for (var offset = 0; offset < list.length; offset += 4) {
        marks[view.getUint32(offset)] = 0xFF;
      }
    }
    final wanted = included.length;
    var count = 0;
    for (var id = 1; id <= largest; id++) {
      if (marks[id] == wanted) count += 1;
    }
    final result = Uint32List(count);
    var next = 0;
    if (ranking != null) {
      final view = ByteData.sublistView(ranking);
      for (var offset = 0; offset < ranking.length; offset += 4) {
        final id = view.getUint32(offset);
        if (marks[id] != wanted) continue;
        result[next++] = id;
        // A ranking that names a work twice shows it once.
        marks[id] = 0xFF;
      }
      return next == count ? result : Uint32List.sublistView(result, 0, next);
    }
    for (var id = largest; id >= 1; id--) {
      if (marks[id] == wanted) result[next++] = id;
    }
    return result;
  }
}
