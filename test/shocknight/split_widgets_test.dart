import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/entry_editor.dart';
import 'package:monekin/app/shocknight/payment_page.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/payment_allocations.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  late LedgerService ledger;
  setUpAll(setupUi);
  setUp(() async {
    db = await financeFixture();
    ledger = LedgerService(db);
    await db.customStatement("""
      INSERT INTO accounts
        (id,name,iniValueMinor,iniValueScale,date,type,iconId,displayOrder,color,currencyId)
      VALUES ('extra','Запасная',0,100,'2020-06-05T00:00:00.000Z','money','credit_card',3,'526FB8','RUB')
    """);
  });
  tearDown(() async {
    await db.close();
  });

  void size(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(340, 740);
    addTearDown(tester.view.reset);
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  final purchase = FinanceDraft(
    merchant: 'Лента',
    totalMinor: 250000,
    date: DateTime.now(),
    accountId: 'sf-card',
    source: DraftSource.file,
    receipt: true,
    items: const [
      LineItem(name: 'Креветки', totalMinor: 200000, priceMinor: 200000),
      LineItem(
        name: 'Мыло',
        totalMinor: 50000,
        priceMinor: 50000,
        categoryId: '6_6',
      ),
    ],
    payments: const [
      Payment('sf-card', 100000),
      Payment('extra', 100000),
      Payment('sf-cash', 50000),
    ],
  );

  testWidgets(
    'split across three accounts keeps every imported leg and the exact remainder',
    (tester) async {
      size(tester);
      FinanceDraft? edited;
      await tester.pumpWidget(
        testApp(
          Builder(
            builder: (ctx) => FilledButton(
              onPressed: () async {
                edited = await editDraft(ctx, db, draft: purchase);
              },
              child: const Text('Open'),
            ),
          ),
          GlobalKey(),
        ),
      );
      await tap(tester, find.text('Open'));
      await tap(tester, find.text(t.sf.split_setup));
      expect(find.text('Запасная'), findsOneWidget);
      expect(find.text(MinorUnits.rub(50000)), findsWidgets);
      final second = find.byKey(const ValueKey('split-input-1'));
      await tester.enterText(second, '1500');
      await tap(tester, find.text(t.sf.confirm));
      expect(find.text(t.sf.split_error), findsOneWidget);
      await tester.enterText(second, '1099,99');
      await tap(tester, find.text(t.sf.confirm));
      await tap(tester, find.text(t.sf.save));
      expect(edited!.payments.map((p) => p.accountId), [
        'sf-card',
        'extra',
        'sf-cash',
      ]);
      expect(edited!.payments.map((p) => p.amountMinor), [
        100000,
        109999,
        40001,
      ]);
      await ledger.save(edited!, confirmed: true);
      expect((await db.select(db.transactions).get()).length, 3);
    },
  );

  testWidgets(
    'refund selected product on the chosen payment only after confirmation',
    (tester) async {
      size(tester);
      final tx = (await ledger.save(purchase)).tx!;
      await tester.pumpWidget(testApp(PaymentPage(db, tx), GlobalKey()));
      await tester.pumpAndSettle();
      await tap(tester, find.text(t.sf.refund));
      await tap(tester, find.text('Наличные · ${MinorUnits.rub(50000)}'));
      expect(find.textContaining(t.sf.refund_portions), findsOneWidget);
      await tap(tester, find.text('Мыло').last);
      await tap(
        tester,
        find.text(t.sf.refund_selection(amount: MinorUnits.rub(10000))),
      );
      expect((await db.select(db.transactions).get()).length, 3);
      await tester.enterText(find.byType(NumberBox).first, '501');
      await tap(tester, find.text(t.sf.save));
      expect(
        find.text(t.sf.refund_limit(amount: MinorUnits.rub(50000))),
        findsNWidgets(2),
      );
      await tester.enterText(find.byType(NumberBox).first, '100');
      await tap(tester, find.text(t.sf.save));
      expect((await db.select(db.transactions).get()).length, 4);
      final remaining = await PaymentAllocations.refundable(db, tx);
      expect(remaining.map((v) => v.available), [100000, 100000, 40000]);
      expect(remaining.last.lines.single.item.name, 'Креветки');
      expect((await db.select(db.sfItems).get()).last.name, 'Мыло');
    },
  );

  test(
    'equal amounts refunded to two parts of one receipt are different events',
    () async {
      final tx = (await ledger.save(purchase)).tx!;
      final options = await PaymentAllocations.refundable(db, tx);
      for (final o in options.take(2)) {
        final result = await ledger.save(
          FinanceDraft(
            merchant: 'Лента',
            totalMinor: 100000,
            date: DateTime.now(),
            accountId: o.accountId,
            source: DraftSource.manual,
            kind: FlowKind.refund,
            refundOf: o.tx,
          ),
        );
        expect(result.state, ImportState.imported);
      }
      expect(
        (await PaymentAllocations.refundable(db, tx)).single.accountId,
        'sf-cash',
      );
    },
  );

  testWidgets(
    'a historical purchase keeps the closed account, missing accounts require a decision',
    (tester) async {
      size(tester);
      await db.customStatement(
        "UPDATE accounts SET closingDate='2024-07-14T00:00:00.000Z' WHERE id='extra'",
      );
      expect(
        (await ledger.eligibleAccounts(DateTime(2024, 7, 14, 23, 59))).keys,
        contains('extra'),
      );
      expect(
        (await ledger.eligibleAccounts(DateTime(2024, 7, 15))).keys,
        isNot(contains('extra')),
      );
      final draft = purchase.copyWith(
        payments: [],
        accountId: 'extra',
        date: DateTime(2024, 7, 15),
      );
      await tester.pumpWidget(
        testApp(EntryEditor(db, draft: draft), GlobalKey()),
      );
      await tester.pumpAndSettle();
      expect(find.text(t.sf.split_unavailable), findsOneWidget);
      await tap(tester, find.text(t.sf.save));
      expect(find.text(t.sf.select_account), findsOneWidget);
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );
}
