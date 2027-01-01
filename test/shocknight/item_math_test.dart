import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/entry_editor.dart';
import 'package:monekin/app/shocknight/import_preview.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp;

const _fiscal = {
  'retailPlace': 'Лента',
  'totalSum': 10000,
  'dateTime': '2026-03-16T13:40:00',
  'operationType': 1,
  'fiscalDriveNumber': '1234567890123456',
  'fiscalDocumentNumber': 14,
  'fiscalSign': '00091',
};
const _item = LineItem(
  name: 'Кофе',
  totalMinor: 10000,
  priceMinor: 6000,
  quantityMicros: 2000000,
);
FinanceDraft sample({
  int discount = 0,
  Map<String, Object?> aliases = const {},
}) => const ReceiptParser()
    .parse(
      jsonEncode({
        ..._fiscal,
        ...aliases,
        'items': [
          {
            'name': 'Кофе',
            'quantity': 2,
            'price': 6000,
            'sum': 10000,
            'discountSum': discount,
          },
        ],
      }),
      source: DraftSource.gmail,
      accountId: 'sf-card',
    )
    .single;
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(setupUi);
  test('a receipt total does not silently validate a conflicting unit price from JSON', () async {
    final receipt = sample();
    expect(receipt.discrepancy, 0);
    expect(receipt.needsReview, isTrue);
    final db = await financeFixture();
    addTearDown(db.close);
    final ledger = LedgerService(db);
    final review = await ledger.save(receipt);
    expect(review.state, ImportState.review);
    expect((await db.select(db.sfImports).getSingle()).reason, 'amount');
    expect(await db.select(db.transactions).get(), isEmpty);
    final saved = await ledger.save(receipt, confirmed: true);
    expect(saved.state, ImportState.imported);
    expect((await db.select(db.sfItems).getSingle()).totalMinor, 10000);
    expect((await db.select(db.transactions).getSingle()).valueMinor, -10000);
  });
  test('line discounts and one kopeck rounding are accepted before automatic import', () {
    expect(sample(discount: 2000).needsReview, isFalse);
    expect(sample(discount: 1999).needsReview, isFalse);
    expect(sample(discount: 2001).needsReview, isFalse);
    expect(sample(discount: 1998).needsReview, isTrue);
  });
  test('FNS aliases cannot provide contradictory identity', () {
    for (final extra in [
      {'fd': '15'},
      {'fp': '0092'},
      {'fn': '1234567890123455'},
      {'fiscalDocumentSign': 87},
    ]) {
      expect(
        () => sample(discount: 2000, aliases: extra),
        throwsFormatException,
      );
    }
    final row = sample(
      discount: 2000,
      aliases: {'fd': '0014', 'fp': 91, 'fn': '1234567890123456'},
    );
    expect(row.needsReview, isFalse);
    expect(row.fp, '00091');
  });
  test('a matching line amount with contradictory payment aliases is never automatic', () {
    expect(
      sample(
        discount: 2000,
        aliases: {'ecashTotalSum': 10000, 'electronically': 12000},
      ).needsReview,
      isTrue,
    );
    expect(
      sample(
        discount: 2000,
        aliases: {'ecashTotalSum': 10000, 'electronically': 10000},
      ).needsReview,
      isFalse,
    );
  });
  test(
    'fractional quantities are rounded once and overflow is held for review',
    () {
      final fractional = _item.copyWith(
        priceMinor: 11121,
        quantityMicros: 375000,
        totalMinor: 4130,
        discountMinor: 40,
      );
      expect(fractional.expectedMinor, 4130);
      expect(fractional.inconsistentPrice, isFalse);
      final tooLarge = _item.copyWith(
        priceMinor: MinorUnits.max,
        quantityMicros: MinorUnits.max,
      );
      expect(tooLarge.expectedMinor, isNull);
      expect(tooLarge.inconsistentPrice, isTrue);
      expect(
        _item.copyWith(discountMinor: 12001, totalMinor: 0).inconsistentPrice,
        isTrue,
      );
      expect(_item.copyWith(quantityMicros: null).inconsistentPrice, isFalse);
    },
  );
  test(
    'a second copy with contradictory prices cannot enrich a confirmed receipt',
    () async {
      final db = await financeFixture();
      addTearDown(db.close);
      final ledger = LedgerService(db);
      final summary = sample().copyWith(items: const [], needsReview: false);
      final first = await ledger.save(summary, confirmed: true);
      final next = await ledger.save(sample().copyWith(needsReview: false));
      expect(next.state, ImportState.review);
      expect(next.tx, first.tx);
      expect(await db.select(db.sfItems).get(), isEmpty);
      expect(
        (await db.select(db.transactions).get()).single.valueMinor,
        -10000,
      );
    },
  );
  testWidgets(
    'a conflicting line cannot be preselected after editing the rest',
    (tester) async {
      final db = await financeFixture();
      addTearDown(db.close);
      final d = sample().copyWith(needsReview: false);
      await tester.pumpWidget(testApp(ImportPreview(db, [d]), GlobalKey()));
      await tester.pumpAndSettle();
      expect(find.text(t.sf.selected_n(n: 0)), findsOneWidget);
      expect(find.text('Сверьте стоимость товара'), findsOneWidget);
      await tester.tap(find.text(t.sf.select_all));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.sf.import_selected));
      await tester.pumpAndSettle();
      expect(find.textContaining(t.sf.line_conflict), findsOneWidget);
      await tester.tap(find.text(t.sf.cancel));
      await tester.pumpAndSettle();
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );
  testWidgets('live recalculation does not replace the printed amount', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 690);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      testApp(const LineEditor({}, _item), GlobalKey(), scale: 1.2),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('120\u00a0₽'), findsOneWidget);
    final numbers = find.byType(NumberBox);
    final discount = find.descendant(
      of: numbers.at(2),
      matching: find.byType(TextField),
    );
    await tester.ensureVisible(discount);
    await tester.enterText(discount, '20');
    await tester.pumpAndSettle();
    expect(find.textContaining('120\u00a0₽'), findsNothing);
    expect(find.text('100'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
