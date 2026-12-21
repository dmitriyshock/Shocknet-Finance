import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/preferences_page.dart';
import 'package:monekin/core/database/services/shocknight/category_matcher.dart';
import 'package:monekin/core/database/services/shocknight/preferences.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show capture, setupUi, testApp;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  late FinancePreferences prefs;
  setUpAll(setupUi);
  setUp(() async {
    db = await financeFixture();
    prefs = FinancePreferences(db);
  });
  tearDown(() async {
    await db.close();
  });

  test('only short aliases and card suffixes are saved, ambiguous suffixes cannot route a payment', () async {
    final accts = await prefs.accounts();
    Future<void> put(String id, String label, String digits) =>
        prefs.putCard(account: id, label: label, suffix: digits);
    await expectLater(
      put('sf-card', '1234 5678 9012 3456', '3456'),
      throwsFormatException,
    );
    await expectLater(
      put('sf-card', 'Т-Банк', '00011111'),
      throwsFormatException,
    );
    await expectLater(put('unknown', 'Т-Банк', '8976'), throwsFormatException);
    await put('sf-card', 'Основная', '0042');
    await expectLater(put('sf-card', 'Вторая', '0042'), throwsFormatException);
    expect(await prefs.cardLookup(accts), {'0042': 'sf-card'});
    await put('sf-cash', 'Запасная', '0042');
    final view = await prefs.load();
    expect(view.ambiguous, {'0042'});
    expect(await prefs.cardLookup(accts), isEmpty);
    await prefs.forget(view.cards.last);
    await prefs.putCard(
      id: view.cards.first.id,
      account: 'sf-card',
      label: 'Новая',
      suffix: '7777',
    );
    expect(await prefs.cardLookup(accts), {'7777': 'sf-card'});
    expect((await prefs.accounts()).length, 2);
  });

  test('rule editor validates flow and priority and cannot overwrite an identical rule', () async {
    Future<void> put(
      String target,
      String text,
      String category,
      int priority, {
      String? id,
    }) => prefs.putRule(
      id: id,
      target: target,
      text: text,
      category: category,
      priority: priority,
    );
    await expectLater(put('sender', 'Саша', '2', 90), throwsFormatException);
    await expectLater(put('item', 'Рыба', '10', 90), throwsFormatException);
    await expectLater(
      put('recipient', 'Саша', '18', -5),
      throwsFormatException,
    );
    await put('recipient', 'Саша', '18', 150);
    await put('merchant', 'Банк', '2', 80);
    await put('sender', 'Саша', '10', 150);
    await expectLater(put('merchant', 'БАНК!', '2', 80), throwsFormatException);
    final d = FinanceDraft(
      merchant: 'Саша, банк',
      totalMinor: 25,
      date: DateTime.now(),
      source: DraftSource.bank,
    );
    final matcher = await CategoryMatcher.load(db);
    expect(matcher.suggest(d), '18');
    expect(matcher.suggest(d.copyWith(kind: FlowKind.income)), '10');
    expect(matcher.suggest(d.copyWith(kind: FlowKind.transfer)), isNull);
    final rule = (await prefs.load()).rules.last;
    await put('merchant', 'Банк', '2', 200, id: rule.id);
    expect((await CategoryMatcher.load(db)).suggest(d), '2');
    await prefs.forget(rule);
    expect((await CategoryMatcher.load(db)).suggest(d), '18');
    expect((await prefs.load()).rules.length, 2);
  });

  test(
    'forgetting an item removes all matching learned revisions only',
    () async {
      await CategoryMatcher.remember(db, 'item', 'Треска', null, '18');
      await CategoryMatcher.remember(db, 'item', 'Треска', '18', '2');
      await CategoryMatcher.remember(db, 'item', 'Ёлка', null, '18');
      final learned = (await prefs.load()).corrections;
      expect(learned.length, 2);
      final fish = learned.singleWhere((c) => c.normalized == 'треска');
      expect(fish.categoryId, '2');
      await prefs.forget(fish);
      expect((await prefs.load()).corrections.single.normalized, 'елка');
    },
  );

  for (final cards in [true, false]) {
    testWidgets('new card and rule inputs at narrow width $cards', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      await tester.pumpWidget(
        testApp(PreferencesPage(db, cards: cards), key, scale: 1.13),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(cards ? t.sf.card_new : t.sf.rule_new));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.enterText(
        find.byType(TextField).first,
        cards ? 'Основная' : 'Чай',
      );
      await tester.enterText(
        find.byType(TextField).last,
        cards ? '0042' : '100',
      );
      if (!cards) {
        await tester.tap(find.text(t.sf.category));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('selection-query')),
          'продукты',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Еда  ·  Продукты'));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(find.text(t.sf.save));
      await tester.tap(find.text(t.sf.save));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining(cards ? '0042' : 'чай'), findsOneWidget);
      await capture(tester, key, cards ? 'cards' : 'rules');
    });
  }
}
