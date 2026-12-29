import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/shocknight/history_service.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/payment_allocations.dart';
import 'package:monekin/core/database/services/shocknight/refund_links.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'database_fixture.dart';

void main() {
  late AppDB db;
  late RefundLinks links;
  late LedgerService ledger;
  final day = DateTime(2026, 1, 29, 17, 45);
  final sale = FinanceDraft(
    merchant: 'Пятёрочка',
    totalMinor: 14789,
    date: day,
    accountId: 'sf-card',
    categoryId: '2_2',
    source: DraftSource.manual,
  );
  final goods = sale.copyWith(
    source: DraftSource.file,
    receipt: true,
    items: const [
      LineItem(name: 'Молоко 3,2%', totalMinor: 6789, categoryId: '2_2'),
      LineItem(name: 'Мыло', totalMinor: 8000, categoryId: '6_6'),
    ],
  );
  final credit = sale.copyWith(
    merchant: 'Возврат по карте',
    kind: FlowKind.refund,
    source: DraftSource.bank,
    categoryId: '6_6',
    totalMinor: 6000,
    bankId: 'test-bank-credit',
    date: DateTime(2026, 2, 2, 16),
  );

  setUp(() async {
    db = await financeFixture();
    links = RefundLinks(db);
    ledger = LedgerService(db);
  });

  tearDown(() async {
    await HistoryService(db).check();
    await db.close();
  });

  Future<String> create(FinanceDraft d) async => (await ledger.save(
    d,
    action: ImportAction.separate,
    confirmed: true,
  )).tx!;

  test('manual bank link corrects category and subscription, no new posting and reversible', () async {
    final original = await create(sale.copyWith(subscription: true));
    final batch = await ledger.saveBatch([credit]);
    final id = batch.entries.single.tx!;
    final bank = await links.credit(id);
    final purchase = (await links.purchases(bank)).rows.single;
    expect(purchase.id, original);
    expect(purchase.available, 14789);
    final stats = AnalyticsService(db);
    final period = ReportWindow.forDate(credit.date);
    final before = await stats.report(period);
    expect(before.entries.single.categoryId, '6_6');
    final unchanged = await HistoryService(db).snapshot();
    await links.connect(bank, purchase);
    final after = await stats.report(period);
    expect(after.entries.single.categoryId, '2_2');
    expect(after.expense, -6000);
    expect(after.subscriptions, -6000);
    expect(after.storeTotals.single.label, sale.merchant);
    final rawSearch = await stats.report(
      period,
      filter: const ReportFilter(query: 'Возврат по карте'),
    );
    expect(rawSearch.entries.single.id, id);
    final storeSearch = await stats.report(
      period,
      filter: const ReportFilter(query: 'пятерочка'),
    );
    expect(storeSearch.expense, -6000);
    expect(after.income, 0);
    expect(after.balance, before.balance);
    expect((await links.forPurchase(original)).single.id, id);
    expect((await ledger.save(credit)).state, ImportState.duplicate);
    expect(await db.select(db.transactions).get(), hasLength(2));
    await expectLater(ledger.undoStatement(batch.id), throwsFormatException);
    await expectLater(links.connect(bank, purchase), throwsFormatException);
    await expectLater(links.disconnect(bank), throwsFormatException);
    final linked = await links.credit(id);
    await links.disconnect(linked);
    expect((await stats.report(period)).subscriptions, 0);
    expect((await stats.report(period)).entries.single.categoryId, '6_6');
    expect((await links.forPurchase(original)), isEmpty);
    final detached = await HistoryService(db).snapshot();
    for (final table in [
      'transactions',
      'sf_ledger',
      'sf_claims',
      'sf_receipts',
    ]) {
      expect(detached.tables[table], unchanged.tables[table]);
    }
    expect(await ledger.undoStatement(batch.id), 1);
    expect((await db.select(db.transactions).get()).single.id, original);
  });

  test('search supports Cyrillic, product, account, literal %, amount and tied-date pages', () async {
    for (final name in ['Пятёрочка', 'ПЯТЕРОЧКА', 'У дома']) {
      await create(goods.copyWith(merchant: name));
    }
    await create(sale.copyWith(totalMinor: 5999));
    await create(sale.copyWith(date: DateTime(2026, 2, 3)));
    await create(sale.copyWith(date: DateTime(2026, 2, 2, 21)));
    final bank = await links.credit(await create(credit));
    final first = await links.purchases(bank, size: 2);
    expect(first.more, isTrue);
    final second = await links.purchases(bank, size: 2, after: first.rows.last);
    expect(second.more, isFalse);
    expect({...first.rows, ...second.rows}, hasLength(4));
    for (final e in {
      'пятерочк': 3,
      'молоко': 3,
      '3,2%': 3,
      'картА': 4,
      '147,89': 4,
      '%': 3,
      "' OR 1=1 --": 0,
      'наличные': 0,
    }.entries) {
      expect(
        (await links.purchases(bank, query: e.key)).rows,
        hasLength(e.value),
        reason: e.key,
      );
    }
    await expectLater(links.purchases(bank, size: 0), throwsFormatException);
    await expectLater(
      links.purchases(bank, query: 'я' * 151),
      throwsFormatException,
    );
  });

  test(
    'stale preview cannot over-credit a payment after another refund or edit',
    () async {
      final tx = await create(goods);
      final a = await links.credit(await create(credit));
      final b = await links.credit(
        await create(
          credit.copyWith(totalMinor: 9000, bankId: 'test-second-credit'),
        ),
      );
      final old = (await links.purchases(a)).rows.single;
      await links.connect(b, old);
      await expectLater(links.connect(a, old), throwsFormatException);
      expect((await links.purchases(a)).rows, isEmpty);
      expect(
        (await PaymentAllocations.refundable(db, tx)).single.available,
        5789,
      );
      final unlinked = await links.credit(b.id);
      await links.disconnect(unlinked);
      final fresh = (await links.purchases(a)).rows.single;
      final original = await ledger.draftFor(tx);
      await ledger.updatePayment(
        tx,
        original.copyWith(merchant: 'Другая покупка'),
        expected: original,
      );
      await expectLater(links.connect(a, fresh), throwsFormatException);
      expect((await links.credit(a.id)).original, isNull);
      final changed = (await links.purchases(a)).rows.single;
      await db.customStatement('UPDATE transactions SET date=? WHERE id=?', [
        DateTime(2026, 3, 1).millisecondsSinceEpoch ~/ 1000,
        tx,
      ]);
      await expectLater(links.connect(a, changed), throwsFormatException);
      expect((await links.credit(a.id)).original, isNull);
    },
  );

  test('split receipt is credited against selected account only and retains its two legs', () async {
    final original = await create(
      goods.copyWith(
        payments: const [Payment('sf-card', 8000), Payment('sf-cash', 6789)],
      ),
    );
    final bank = await links.credit(await create(credit));
    final candidates = (await links.purchases(bank)).rows;
    expect(candidates, hasLength(2));
    final cash = candidates.singleWhere((e) => e.accountId == 'sf-cash');
    await links.connect(bank, cash);
    expect((await links.forPurchase(original)).single.id, bank.id);
    final remaining = await PaymentAllocations.refundable(db, original);
    expect(
      remaining.singleWhere((e) => e.accountId == 'sf-card').available,
      8000,
    );
    expect(
      remaining.singleWhere((e) => e.accountId == 'sf-cash').available,
      789,
    );
    final report = await AnalyticsService(db)
        .report(ReportWindow.forDate(credit.date));
    expect(report.expense, -6000);
    expect(
      report.entries.single.details
          .map((i) => i.amount)
          .reduce((a, b) => a + b),
      -6000,
    );
    expect(await db.select(db.sfItems).get(), hasLength(2));
  });

  test(
    'link between two fiscal documents follows a late attached sale receipt',
    () async {
      final original = await create(
        sale.copyWith(source: DraftSource.bank, bankId: 'test-sale'),
      );
      final refund = await links.credit(
        await create(credit.copyWith(receipt: true)),
      );
      await links.connect(refund, (await links.purchases(refund)).rows.single);
      expect((await db.select(db.sfReceipts).getSingle()).originalId, isNull);
      final result = await ledger.save(goods);
      expect(result.state, ImportState.linked);
      expect(result.tx, original);
      final documents = await db.select(db.sfReceipts).get();
      final receipt = documents.firstWhere((e) => e.refund == 1);
      expect(receipt.originalId, documents.firstWhere((e) => e.refund == 0).id);
      await links.disconnect(await links.credit(refund.id));
      expect(
        (await db.select(db.sfReceipts).get())
            .firstWhere((e) => e.refund == 1)
            .originalId,
        isNull,
      );
    },
  );

  test('confirming a bank refund as a duplicate does not drop the intended purchase link', () async {
    final tx = await create(goods);
    final bank = await create(credit);
    final manual = credit.copyWith(
      source: DraftSource.manual,
      bankId: null,
      refundOf: tx,
    );
    final match = await ledger.save(
      manual,
      confirmed: true,
      action: ImportAction.link,
      linkTo: bank,
    );
    expect(match.state, ImportState.linked);
    expect((await links.credit(bank)).original, tx);
    expect(
      (await PaymentAllocations.refundable(db, tx)).single.available,
      8789,
    );
    final other = await create(goods.copyWith(merchant: 'Другой продавец'));
    await expectLater(
      ledger.save(
        manual.copyWith(refundOf: other),
        confirmed: true,
        action: ImportAction.link,
        linkTo: bank,
      ),
      throwsFormatException,
    );
    expect((await links.credit(bank)).original, tx);
    expect(await db.select(db.transactions).get(), hasLength(3));
  });
}
