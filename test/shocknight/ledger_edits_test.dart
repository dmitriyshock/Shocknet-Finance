import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/shocknight/history_service.dart';
import 'package:monekin/core/database/services/shocknight/ledger_links.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/queries.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'database_fixture.dart';

void main() {
  late AppDB db;
  late LedgerService ledger;
  late TransactionService legacy;
  late LedgerLinks links;
  final date = DateTime(2026, 1, 25, 10, 20);
  final purchase = FinanceDraft(
    merchant: 'Магнит',
    totalMinor: 11500,
    date: date,
    accountId: 'sf-card',
    source: DraftSource.manual,
    categoryId: '2_2',
  );
  final receipt = purchase.copyWith(
    source: DraftSource.file,
    receipt: true,
    items: const [
      LineItem(name: 'Кофе', totalMinor: 5000),
      LineItem(name: 'Молоко', totalMinor: 6500),
    ],
  );
  final split = receipt.copyWith(
    payments: const [Payment('sf-card', 10000), Payment('sf-cash', 1500)],
  );
  final bank = purchase.copyWith(source: DraftSource.bank, bankId: 'test-123');
  Future<TransactionInDB> transaction(String id) =>
      (db.select(db.transactions)..where((t) => t.id.equals(id))).getSingle();
  setUp(() async {
    db = await financeFixture();
    ledger = LedgerService(db);
    legacy = TransactionService.forTesting(db);
    links = LedgerLinks(db);
  });
  tearDown(() async {
    await HistoryService(db).check();
    await db.close();
  });
  test(
    'deleting a parent cannot silently orphan a refund, even across accounts',
    () async {
      final payment = (await ledger.save(purchase)).tx!;
      final refund = (await ledger.save(
        purchase.copyWith(
          kind: FlowKind.refund,
          refundOf: payment,
          accountId: 'sf-cash',
          totalMinor: 3800,
          date: date.add(const Duration(days: 1)),
        ),
      )).tx!;
      await expectLater(ledger.removePayment(payment), throwsFormatException);
      await expectLater(
        legacy.deleteSelection([payment]),
        throwsFormatException,
      );
      await expectLater(links.removeAccount('sf-card'), throwsFormatException);
      expect((await ledger.draftFor(refund)).refundOf, payment);
      await legacy.deleteSelection([payment, refund]);
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );

  test(
    'deleting a split basket requires handling the partial refund first',
    () async {
      final payment = (await ledger.save(split)).tx!;
      final receiptId = (await db.select(db.sfReceipts).getSingle()).id;
      final refund = (await ledger.save(
        purchase.copyWith(
          kind: FlowKind.refund,
          refundOf: payment,
          totalMinor: 900,
          date: date.add(const Duration(days: 1)),
        ),
      )).tx!;
      await expectLater(ledger.removeReceipt(receiptId), throwsFormatException);
      expect(await db.select(db.transactions).get(), hasLength(3));
      expect((await ledger.draftFor(refund)).refundOf, payment);
      await ledger.removePayment(refund);
      await ledger.removeReceipt(receiptId);
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(await db.select(db.sfItems).get(), isEmpty);
    },
  );

  test('in-place receipt edit conserves item allocations and rejects a stale editor', () async {
    final id = (await ledger.save(receipt)).tx!;
    final old = await ledger.draftFor(id);
    expect(old.items, hasLength(2));
    final next = old.copyWith(
      merchant: 'Магнит у дома',
      totalMinor: 11251,
      discountMinor: 249,
      notes: 'Вечер',
      items: [
        old.items.first.copyWith(categoryId: '2_8'),
        old.items.last,
      ],
    );
    await ledger.updatePayment(id, next, expected: old);
    final edited = await ledger.draftFor(id);
    expect(edited.notes, 'Вечер');
    expect(edited.totalMinor, 11251);
    expect(edited.items.first.categoryId, '2_8');
    final items = await db.select(db.sfItems).get();
    expect(items.fold(0, (int n, line) => n + line.allocatedMinor), 11251);
    expect((await transaction(id)).valueMinor, -11251);
    await expectLater(
      ledger.updatePayment(id, old, expected: old),
      throwsFormatException,
    );
    expect((await transaction(id)).title, 'Магнит у дома');
    await expectLater(
      ledger.setItemCategory(items.first.id, '10'),
      throwsFormatException,
    );
    expect((await ledger.draftFor(id)).items.first.categoryId, '2_8');
  });
  test(
    'a bank ID attached after a receipt retains its account and amount',
    () async {
      final id = (await ledger.save(receipt)).tx!;
      expect((await ledger.save(bank)).state, ImportState.linked);
      expect(await db.hasBankClaim(id), isTrue);
      final old = await ledger.draftFor(id);
      await expectLater(
        ledger.updatePayment(id, old.copyWith(totalMinor: 100)),
        throwsFormatException,
      );
      await expectLater(
        ledger.updatePayment(id, old.copyWith(accountId: 'sf-cash')),
        throwsFormatException,
      );
      await ledger.updatePayment(
        id,
        old.copyWith(notes: 'Проверено'),
        expected: old,
      );
      expect((await ledger.save(bank)).state, ImportState.duplicate);
      expect((await transaction(id)).notes, 'Проверено');
    },
  );
  test(
    'upstream editors can change notes but cannot unbalance a linked receipt',
    () async {
      final id = (await ledger.save(receipt)).tx!;
      final row = await transaction(id);
      expect(await links.hasLink(id), isTrue);
      expect(
        await legacy.updateTransaction(row.copyWith(notes: const Value('OK'))),
        1,
      );
      expect((await ledger.draftFor(id)).notes, 'OK');
      await expectLater(
        legacy.updateTransaction(row.copyWith(valueMinor: -11501)),
        throwsFormatException,
      );
      expect((await transaction(id)).valueMinor, -11500);
      final account = await (db.select(
        db.accounts,
      )..where((a) => a.id.equals('sf-card'))).getSingle();
      await expectLater(
        links.guardAccount(account.copyWith(currencyId: 'USD')),
        throwsFormatException,
      );
      expect(await legacy.deleteTransaction(id), 1);
      expect(await db.select(db.sfReceipts).get(), isEmpty);
      expect(await db.select(db.sfItems).get(), isEmpty);
    },
  );
  test('split accounts, standalone removal and incomplete bulk deletion are atomic', () async {
    final id = (await ledger.save(split)).tx!;
    final extra = (await ledger.save(purchase.copyWith(totalMinor: 1234))).tx!;
    final row = await transaction(id);
    final original = await ledger.draftFor(id);
    expect(original.payments.map((p) => p.amountMinor), [10000, 1500]);
    await expectLater(
      ledger.updatePayment(id, original),
      throwsFormatException,
    );
    await expectLater(
      legacy.updateTransaction(
        row.copyWith(date: date.add(const Duration(days: 2))),
      ),
      throwsFormatException,
    );
    await expectLater(legacy.deleteTransaction(id), throwsFormatException);
    await expectLater(links.removeAccount('sf-card'), throwsFormatException);
    await expectLater(
      legacy.deleteSelection([extra, id]),
      throwsFormatException,
    );
    expect(await db.select(db.accounts).get(), hasLength(2));
    final all = await db.select(db.transactions).get();
    expect(all, hasLength(3));
    expect(
      (await AnalyticsService(db).report(ReportWindow.forDate(date))).expense,
      12734,
    );
    await legacy.deleteSelection(all.map((e) => e.id));
    expect(await db.select(db.transactions).get(), isEmpty);
    expect(await db.select(db.sfReceipts).get(), isEmpty);
    expect(await db.select(db.sfItems).get(), isEmpty);
  });
  test('confirmed single account removal clears its documents and retains the other account', () async {
    await ledger.save(receipt);
    await ledger.save(
      purchase.copyWith(accountId: 'sf-cash', totalMinor: 3000),
    );
    expect(await links.removeAccount('sf-card'), 1);
    expect((await db.select(db.transactions).getSingle()).accountID, 'sf-cash');
    expect(await db.select(db.sfReceipts).get(), isEmpty);
    expect(await db.select(db.sfItems).get(), isEmpty);
    expect(await db.select(db.sfClaims).get(), isEmpty);
  });
  test(
    'refund references and immutable fiscal amounts survive failed edits',
    () async {
      final id = (await ledger.save(
        receipt.copyWith(fn: '1', fd: '2', fp: '3'),
      )).tx!;
      final d = await ledger.draftFor(id);
      expect(d.fiscal, isTrue);
      await expectLater(
        ledger.updatePayment(id, d.copyWith(totalMinor: 1)),
        throwsFormatException,
      );
      final refund = (await ledger.save(
        purchase.copyWith(
          kind: FlowKind.refund,
          refundOf: id,
          totalMinor: 3500,
        ),
      )).tx!;
      final correction = await ledger.draftFor(refund);
      expect(correction.kind, FlowKind.refund);
      expect(correction.refundOf, id);
      await expectLater(
        ledger.updatePayment(refund, correction.copyWith(refundOf: null)),
        throwsFormatException,
      );
      await expectLater(
        ledger.updatePayment(refund, correction.copyWith(totalMinor: 6500)),
        throwsFormatException,
      );
      expect(
        (await AnalyticsService(db).report(ReportWindow.forDate(date))).expense,
        8000,
      );
    },
  );
}
