import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/accounts/balance_correction_modal.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/home_panel.dart';
import 'package:monekin/core/database/services/account/account_service.dart';
import 'package:monekin/core/database/services/shocknight/balance_updates.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/models/account/account.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(setupUi);
  late AppDB db;
  final today = DateTime.now();
  final tomorrow = DateTime(today.year, today.month, today.day + 1);
  Future<Account> load() async {
    final row = await (db.select(
      db.accounts,
    )..where((t) => t.id.equals('sf-card'))).getSingle();
    final currency = await (db.select(
      db.currencies,
    )..where((t) => t.code.equals(row.currencyId))).getSingle();
    return Account.fromDB(row, currency);
  }

  setUp(() async {
    db = await financeFixture();
    await db.customStatement(
      "UPDATE accounts SET iniValueMinor=1000500000, iniValueScale=100000000 WHERE id='sf-card'",
    );
  });
  tearDown(() => db.close());
  test('loading an existing account preserves the exact migrated opening and scale', () async {
    final card = await load();
    expect(card.iniValueMinor, 1000500000);
    expect(card.iniValueScale, 100000000);
    expect(card.iniValue, 10.005);
  });

  testWidgets(
    'opening editor accepts a migrated eight-digit opening and changes only the requested account',
    (tester) async {
      final accounts = await AnalyticsService(db).balances(tomorrow);
      final index = accounts.indexWhere((a) => a.id == 'sf-card');
      expect(accounts[index].opening, 1001);
      await tester.pumpWidget(
        testApp(
          Builder(
            builder: (context) => FilledButton(
              onPressed: () => openingBalances(context, db, accounts),
              child: const Text('Остатки'),
            ),
          ),
          GlobalKey(),
        ),
      );
      await tester.tap(find.text('Остатки'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(index), '−1 234,56');
      await tester.tap(find.text(t.sf.save));
      await tester.pumpAndSettle();
      expect((await load()).iniValueMinor, -123456);
      expect((await load()).iniValueScale, 100);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  final changed = throwsA(
    isA<FormatException>().having((e) => e.message, 'reason', 'changed'),
  );

  test('saving one cash opening leaves untouched precision intact and rejects stale batches atomically', () async {
    final edits = BalanceUpdates(db);
    final original = await AnalyticsService(db).balances(tomorrow);
    await edits.setOpenings(original, {'sf-card': 1001, 'sf-cash': 555});
    final card = await load();
    expect((card.iniValueMinor, card.iniValueScale), (1000500000, 100000000));
    await expectLater(
      edits.setOpenings(original, {'sf-card': 1010, 'sf-cash': 999}),
      changed,
    );
    expect((await load()).iniValueMinor, 1000500000);
    expect((await edits.current('sf-cash')).minor, 555);
    await expectLater(
      edits.setOpenings(original, {'sf-card': MinorUnits.max + 1}),
      throwsFormatException,
    );
    await expectLater(edits.setOpenings(original, {'missing': 1}), changed);
    expect((await load()).iniValueMinor, 1000500000);
  });

  test('two accounts showing the same rounded number still check the stored precision', () async {
    final edits = BalanceUpdates(db);
    final original = await edits.current('sf-card');
    await db.customStatement(
      "UPDATE accounts SET iniValueMinor=1001, iniValueScale=100 WHERE id='sf-card'",
    );
    expect((await edits.current('sf-card')).minor, original.minor);
    await expectLater(edits.setCurrent(original, 400), changed);
    await expectLater(edits.setOpenings([original], {'sf-card': 400}), changed);
    expect((await load()).iniValueMinor, 1001);
  });

  Future<void> post() async {
    await LedgerService(db).save(
      FinanceDraft(
        date: DateTime(today.year, today.month, today.day),
        accountId: 'sf-card',
        merchant: 'Кофе',
        totalMinor: 154,
        source: DraftSource.manual,
      ),
      confirmed: true,
    );
  }

  test('a new transaction blocks a stale correction and never becomes part of the opening', () async {
    final edits = BalanceUpdates(db);
    final original = await edits.current('sf-card');
    expect(original.minor, 1001);
    await edits.setCurrent(original, 1001);
    expect((await load()).iniValueMinor, 1000500000);
    await post();
    await expectLater(edits.setCurrent(original, 500), changed);
    final after = await edits.current('sf-card');
    expect(after.minor, 847);
    await edits.setCurrent(after, -203);
    expect((await edits.current('sf-card')).minor, -203);
    expect((await load()).iniValueMinor, -49);
    final tx = await db.select(db.transactions).get();
    expect(tx.single.valueMinor, -154);
  });

  test(
    'edits to name and opening retain each other even on a stale account copy',
    () async {
      final old = await load(), service = AccountService.forTesting(db);
      final edits = BalanceUpdates(db);
      final before = await edits.current('sf-card');
      expect(
        await service.updateAccount(old.copyWith(name: 'Для покупок')),
        isTrue,
      );
      await edits.setCurrent(before, 76543);
      expect((await load()).name, 'Для покупок');
      expect(
        await service.updateAccount(old.copyWith(name: 'Зарплатная')),
        isTrue,
      );
      final saved = await load();
      expect(saved.name, 'Зарплатная');
      expect((saved.iniValueMinor, saved.iniValueScale), (76543, 100));
      expect((await db.select(db.transactions).get()), isEmpty);
    },
  );

  test('cash balance follows currency precision and excludes closed and investment accounts', () async {
    final edits = BalanceUpdates(db);
    await db.customStatement(
      "INSERT INTO currencies VALUES('JPY','¥','Иена',0,0,0),('BTC','₿','Биткоин',8,0,1)",
    );
    await db.customStatement(
      "UPDATE accounts SET currencyId='JPY',iniValueMinor=-105,iniValueScale=10 WHERE id='sf-card'",
    );
    final jpy = await edits.current('sf-card');
    expect((jpy.digits, jpy.currency, jpy.minor), (0, 'JPY', -11));
    expect((await AnalyticsService(db).balances(tomorrow)).map((a) => a.id), [
      'sf-cash',
    ]);
    await edits.setCurrent(jpy, 99);
    expect((await load()).iniValueScale, 1);
    await db.customStatement(
      "UPDATE accounts SET currencyId='BTC' WHERE id='sf-card'",
    );
    final btc = await edits.current('sf-card');
    expect((btc.digits, btc.currency, btc.minor), (8, 'BTC', 9900000000));
    await expectLater(edits.setCurrent(jpy, 120), changed);
    await edits.setCurrent(btc, 1234567);
    expect((await load()).iniValueMinor, 1234567);
    expect((await load()).iniValueScale, 100000000);
    await db.customStatement(
      "UPDATE accounts SET type='investment' WHERE id='sf-card'",
    );
    await expectLater(edits.current('sf-card'), changed);
    await db.customStatement(
      "UPDATE accounts SET type='money', closingDate=date WHERE id='sf-card'",
    );
    await expectLater(edits.current('sf-card'), changed);
  });

  testWidgets(
    'correction shows Russian decimals, never accepts a formula, and reloads after concurrent changes',
    (tester) async {
      final card = await load();
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        testApp(
          Builder(
            builder: (context) => FilledButton(
              onPressed: () => sheet<void>(
                context,
                (_) => BalanceCorrectionModal(account: card, db: db),
              ),
              child: const Text('Остаток'),
            ),
          ),
          GlobalKey(),
        ),
      );
      await tester.tap(find.text('Остаток'));
      await tester.pumpAndSettle();
      final field = find.byType(TextFormField);
      expect(find.text('10,01'), findsOneWidget);
      for (final value in ['NaN', '1*2', 'Infinity', '123,0001']) {
        await tester.enterText(field, value);
        await tester.tap(find.text(t.ui_actions.save));
        await tester.pumpAndSettle();
        expect(
          find.text(
            value == '123,0001'
                ? t.sf.balance_precision(n: 2)
                : t.sf.invalid_number,
          ),
          findsOneWidget,
        );
        expect((await load()).iniValueMinor, 1000500000);
      }
      await tester.enterText(field, '500,00');
      await post();
      await tester.tap(find.text(t.ui_actions.save));
      await tester.pumpAndSettle();
      expect(find.text(t.sf.balance_changed), findsOneWidget);
      expect(find.text('8,47'), findsOneWidget);
      expect((await load()).iniValueMinor, 1000500000);
      await tester.enterText(field, '−1 234,56 ₽');
      await tester.tap(find.text(t.ui_actions.save));
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect((await BalanceUpdates(db).current('sf-card')).minor, -123456);
      expect((await load()).iniValueMinor, -123302);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
