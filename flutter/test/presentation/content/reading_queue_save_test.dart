import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/reading_queue.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/reading_queue_views.dart';

void main() {
  testWidgets('each work in Up Next has a bookmark that saves it to the library', (tester) async {
    final covers = Directory.systemTemp.createTempSync('queue-save');
    addTearDown(() => covers.deleteSync(recursive: true));
    final queue = ReadingQueue(MemoryPreferences(), covers: covers)
      ..add(const ReadingQueueItem(id: 1, title: 'One', artists: 'A', details: ''))
      ..add(const ReadingQueueItem(id: 2, title: 'Two', artists: 'B', details: ''));
    final saved = <int>{2};
    final requests = <ReadingQueueItem>[];
    await tester.pumpWidget(
      CupertinoApp(
        home: CupertinoPageScaffold(
          child: ReadingQueueView(
            queue: queue,
            read: (_) {},
            isSaved: saved.contains,
            save: (_, item) {
              requests.add(item);
              saved.contains(item.id) ? saved.remove(item.id) : saved.add(item.id);
            },
          ),
        ),
      ),
    );
    Icon icon(int id) => tester.widget<Icon>(find.descendant(of: find.byKey(ValueKey('readingQueue.save.$id')), matching: find.byType(Icon)));
    expect(icon(1).icon, CupertinoIcons.bookmark);
    expect(icon(2).icon, CupertinoIcons.bookmark_fill, reason: 'A work in the library shows a filled bookmark');
    await tester.tap(find.byKey(const ValueKey('readingQueue.save.1')));
    await tester.pumpAndSettle();
    expect(requests.single.title, 'One', reason: 'The row passes what it shows, so the work is saved with its title');
    expect(icon(1).icon, CupertinoIcons.bookmark_fill);
    expect([for (final item in queue.items) item.id], [1, 2], reason: 'Saving does not take the work out of Up Next');
  });
}
