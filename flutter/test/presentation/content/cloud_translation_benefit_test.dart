// The limited-time benefit card and the tier list (`CloudTranslationBenefitCard`, `CloudTranslationRanksView` on iOS).

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/chat/cloud_translation.dart';
import 'package:tegnal/presentation/content/cloud_translation_view.dart';

void main() {
  final until = DateTime.now().add(const Duration(days: 84));
  const base = CloudTranslationRank(rank: 'base', weekly: 200, daily: 29);
  final tester = CloudTranslationRank(rank: 'tester', label: '테스터', weekly: 500, daily: 75, shared: 100, until: until);
  final contributor = CloudTranslationRank(rank: 'contributor', label: '기여자', weekly: 1500, daily: 215, shared: 300, until: until);
  const admin = CloudTranslationRank(rank: 'admin', label: '관리자', weekly: 5000, daily: 715);

  Widget app(Widget child) => CupertinoApp(home: CupertinoPageScaffold(child: SingleChildScrollView(child: child)));

  testWidgets('each tier gets its card; an ended benefit becomes a thank-you', (widgetTester) async {
    for (final rung in [tester, contributor, admin]) {
      await widgetTester.pumpWidget(app(CloudTranslationBenefitCard(rung: rung, base: base)));
      expect(find.byKey(const ValueKey('cloudTranslation.benefit')), findsOneWidget);
      expect(widgetTester.takeException(), isNull);
    }
    final ended = CloudTranslationRank(rank: 'tester', weekly: 500, daily: 75, until: DateTime.now().subtract(const Duration(minutes: 1)));
    await widgetTester.pumpWidget(app(CloudTranslationBenefitCard(rung: ended, base: base)));
    expect(find.byKey(const ValueKey('cloudTranslation.benefit')), findsNothing);
    expect(find.byKey(const ValueKey('cloudTranslation.benefit.ended')), findsOneWidget);
  });

  testWidgets('the tier list shows every rung and the way to the Discord', (widgetTester) async {
    final status = CloudTranslationStatus(enabled: true, tier: '테스터', rank: 'tester', ranks: [base, tester, contributor, admin]);
    await widgetTester.pumpWidget(CupertinoApp(home: CloudTranslationRanksView(status: status)));
    await widgetTester.pumpAndSettle();
    expect(widgetTester.takeException(), isNull);
    expect(find.byKey(const ValueKey('cloudTranslation.ranks.discord')), findsOneWidget);
  });

  test('days are written in the app language', () {
    expect(cloudTranslationDay(DateTime(2027, 2, 28, 12)), anyOf('Feb 28, 2027', '2027년 2월 28일', '2027年2月28日'));
  });
}
