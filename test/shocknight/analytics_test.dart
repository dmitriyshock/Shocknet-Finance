import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/payment_allocations.dart';
import 'package:monekin/core/database/services/shocknight/queries.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'database_fixture.dart';

void main() {
  late AppDB db;
  late LedgerService ledger;
  late AnalyticsService stats;
  final date = DateTime(2026, 1, 1, 17, 30);
  final period = ReportWindow.forDate(date);
  final asOf = DateTime(2026, 1, 26);
  final purchase = FinanceDraft(
    merchant: 'Лента',
    totalMinor: 250001,
    date: date,
    accountId: 'sf-card',
    source: DraftSource.file,
    receipt: true,
    items: const [
      LineItem(name: 'Креветки', totalMinor: 200001, priceMinor: 200001),
      LineItem(
        name: 'Мыло',
        totalMinor: 50000,
        priceMinor: 50000,
        categoryId: '6_6',
      ),
    ],
    payments: const [Payment('sf-card', 150001), Payment('sf-cash', 100000)],
  );
  final income = FinanceDraft(
    merchant: 'Зарплата',
    totalMinor: 1000000,
    date: date,
    kind: FlowKind.income,
    accountId: 'sf-card',
    source: DraftSource.manual,
  );
  final transfer = income.copyWith(
    merchant: 'Кошелёк',
    totalMinor: 310000,
    kind: FlowKind.transfer,
    destinationId: 'sf-cash',
  );
  setUp(() async {
    db = await financeFixture();
    ledger = LedgerService(db);
    stats = AnalyticsService(db);
  });
  tearDown(() async {
    await db.close();
  });

  test('legacy fractional rubles, integer rubles and both sides of transfers use kopecks without modifying history', () async {
    await db.customStatement(
      "UPDATE accounts SET iniValueMinor=1000500000, iniValueScale=100000000 WHERE id='sf-card'",
    );
    await db.writeSql(db.transactions, '''
      INSERT INTO transactions(id,date,accountID,valueMinor,valueScale,title,type,categoryID,receivingAccountID,valueInDestinyMinor,valueInDestinyScale)
      VALUES ('fraction',?,'sf-card',124500000,100000000,'Вознаграждение','I','10',NULL,NULL,100),
        ('unknown',?,'sf-card',-312345678,100000000,'Кофе','E','2_1',NULL,NULL,100),
        ('negative-half',?,'sf-card',-125,1000,'Доставка','E','2_1',NULL,NULL,100),
        ('ruble',?,'sf-card',2,1,'Доход','I','10',NULL,NULL,100),
        ('transfer',?,'sf-card',300000000,100000000,'Перевод','T',NULL,'sf-cash',30,10)
    ''', List.filled(5, date));
    final r = await stats.report(period, now: asOf);
    expect(r.entries, hasLength(5));
    expect(r.accounts.firstWhere((a) => a.id == 'sf-card').opening, 1001);
    expect(r.accounts.firstWhere((a) => a.id == 'sf-cash').minor, 300);
    expect(r.income, 325);
    expect(r.expense, 325);
    expect(r.balance, 1001);
    expect(
      (await db.firstRow(
        "SELECT valueMinor FROM transactions WHERE id='unknown'",
      ))!.data['valueMinor'],
      -312345678,
    );
  });
  test('every supported monetary scale agrees with integer half-away-from-zero conversion', () async {
    for (final scale in MinorUnits.scales) {
      for (final n in [
        -1000005,
        -500000,
        -99,
        -5,
        -1,
        0,
        1,
        5,
        45,
        199,
        500000,
        1000005,
      ]) {
        final value = await db.firstRow(
          'SELECT ${RubColumn.posted.kopecks} AS k FROM (SELECT ? AS valueMinor, ? AS valueScale) t',
          [n, scale],
        );
        expect(value!.data['k'], MinorUnits.ratio(n, 100, scale));
      }
    }
  });

  test(
    'ruble ledger: transfers affect the two accounts once, not spending',
    () async {
      await ledger.saveBatch([income, transfer, purchase]);
      final report = await stats.report(period, now: asOf);
      expect(report.balance, 749999);
      expect(report.accounts.map((e) => e.minor), [539999, 210000]);
      expect(report.income, 1000000);
      expect(report.expense, 250001);
      expect(report.purchases, 1);
      expect(report.average, 250001);
      expect(report.storeTotals.single.count, 1);
      expect(report.products.map((e) => e.count), [1, 1]);
      expect(report.categoryTotals.map((e) => e.minor), [200001, 50000]);
      expect(report.priceHistory('креветки').single.price, 200001);
      expect(report.forecast(asOf), isNull);
    },
  );
  test('every category and product opens only its allocated shares on both accounts', () async {
    await ledger.saveBatch([income, transfer, purchase]);
    final report = await stats.report(period, now: asOf);
    for (final slice in report.categoryTotals) {
      final rows = report.categoryMovements(slice.category!);
      expect(rows, hasLength(2));
      expect(rows.map((e) => e.accountId).toSet(), {'sf-card', 'sf-cash'});
      expect(rows.every((e) => e.categoryId == slice.category), isTrue);
      expect(MinorUnits.sum(rows.map((e) => -e.amount)), slice.minor);
      expect(MinorUnits.sum(rows.map((e) => -e.actualAmount)), 250001);
      expect(rows.every((e) => e.details.length == 1), isTrue);
    }
    for (final product in report.products) {
      final rows = report.productMovements(product.key);
      expect(MinorUnits.sum(rows.map((e) => e.expenseMinor)), product.minor);
      expect(
        rows.every((e) => e.details.single.item.normalized == product.key),
        isTrue,
      );
    }
    expect(report.categoryMovements('2'), isEmpty);
    expect(report.productMovements('other'), isEmpty);
  });

  test(
    'product contributions group repeated lines and subtract a partial refund',
    () async {
      final original = await ledger.save(
        purchase.copyWith(
          payments: [],
          items: const [
            LineItem(name: 'Креветки', totalMinor: 150001, categoryId: '2_4'),
            LineItem(name: 'Креветки', totalMinor: 50000, categoryId: '2_4'),
            LineItem(name: 'Мыло', totalMinor: 50000, categoryId: '6_6'),
          ],
        ),
      );
      await ledger.save(
        income.copyWith(
          kind: FlowKind.refund,
          refundOf: original.tx,
          totalMinor: 100000,
          merchant: 'Лента',
        ),
      );
      final report = await stats.report(period, now: asOf);
      final rows = report.productMovements('креветки');
      expect(rows, hasLength(2));
      expect(
        rows.where((e) => e.kind == FlowKind.expense).single.amount,
        -200001,
      );
      expect(rows.where((e) => e.kind == FlowKind.refund).single.amount, 80000);
      expect(
        rows.map((e) => e.id),
        report.categoryMovements('2_4').map((e) => e.id),
      );
      expect(MinorUnits.sum(rows.map((e) => e.expenseMinor)), 120001);
      expect(report.expense, 150001);
    },
  );

  test('unitemized purchases drill down once alongside a category of the same name', () async {
    await ledger.saveBatch([
      purchase,
      income.copyWith(
        kind: FlowKind.expense,
        categoryId: '2',
        merchant: 'Рынок',
        totalMinor: 4500,
      ),
    ]);
    final report = await stats.report(period, now: asOf);
    expect(report.categoryMovements('2').single.amount, -4500);
    expect(report.categoryMovements('2').single.title, 'Рынок');
    expect(report.categoryMovements('2_4'), hasLength(2));
    expect(report.productMovements('рынок'), isEmpty);
    for (final slice in report.categoryTotals) {
      expect(
        MinorUnits.sum(
          report.categoryMovements(slice.category!).map((e) => e.expenseMinor),
        ),
        slice.minor,
      );
    }
  });

  test(
    'split allocations preserve the exact category and account marginals',
    () async {
      await ledger.save(purchase);
      final card = await stats.report(
        period,
        filter: const ReportFilter(accounts: {'sf-card'}),
        now: asOf,
      );
      final cash = await stats.report(
        period,
        filter: const ReportFilter(accounts: {'sf-cash'}),
        now: asOf,
      );
      expect(card.expense, 150001);
      expect(cash.expense, 100000);
      expect(
        cash.categoryTotals.first.minor + card.categoryTotals.first.minor,
        200001,
      );
      expect(
        cash.categoryTotals.last.minor + card.categoryTotals.last.minor,
        50000,
      );
      final food = await stats.report(
        period,
        filter: const ReportFilter(categories: {'2'}),
        now: asOf,
      );
      expect(food.expense, 200001);
      expect(food.balance, -250001);
      expect(food.products.single.key, 'креветки');
      final household = await stats.report(
        period,
        filter: const ReportFilter(exclude: {'2_4'}),
        now: asOf,
      );
      expect(household.expense, 50000);
      expect(household.products.single.key, 'мыло');
    },
  );
  test(
    'refund without lines uses original basket allocation including rounding',
    () async {
      final result = await ledger.save(purchase.copyWith(payments: []));
      await ledger.save(
        income.copyWith(
          kind: FlowKind.refund,
          refundOf: result.tx,
          totalMinor: 100000,
          merchant: 'Лента',
        ),
      );
      final report = await stats.report(period, now: asOf);
      expect(report.income, 0);
      expect(report.expense, 150001);
      expect(report.balance, -150001);
      expect(report.categoryTotals.map((v) => v.minor), [120001, 30000]);
      expect(report.products.first.count, 1);
    },
  );
  test('two returns of one kopeck reverse different lines even across month boundaries', () async {
    final sale = await ledger.save(
      purchase.copyWith(
        payments: [],
        totalMinor: 2,
        items: const [
          LineItem(name: 'Кофе', totalMinor: 1, categoryId: '2_8'),
          LineItem(name: 'Молоко', totalMinor: 1, categoryId: '2_5'),
        ],
      ),
    );
    final credit = income.copyWith(
      kind: FlowKind.refund,
      refundOf: sale.tx,
      totalMinor: 1,
      merchant: 'Лента',
      date: DateTime(2026, 1, 29),
    );
    await ledger.save(credit);
    final afterFirst = await PaymentAllocations.refundable(db, sale.tx!);
    expect(afterFirst.single.available, 1);
    expect(afterFirst.single.lines.single.item.name, 'Молоко');
    final february = DateTime(2026, 2, 1);
    await ledger.save(credit.copyWith(date: february));
    expect(await PaymentAllocations.refundable(db, sale.tx!), isEmpty);
    final feb = await stats.report(ReportWindow.forDate(february));
    expect(feb.expense, -1);
    expect(feb.products.single.label, 'Молоко');
    expect(feb.categoryTotals.single.minor, -1);
    final all = await stats.report(ReportWindow.forDate(date, WindowUnit.year));
    expect(all.expense, 0);
    expect(all.categoryTotals.map((c) => c.minor), [0, 0]);
    expect(all.products.map((p) => p.minor), [0, 0]);
    expect(await db.select(db.sfReceipts).get(), hasLength(1));
  });
  test('split returns follow each original payment and deduct previously returned goods', () async {
    final sale = await ledger.save(purchase);
    final options = await PaymentAllocations.refundable(db, sale.tx!);
    expect(options.map((e) => e.available), [150001, 100000]);
    final card = options.first, cash = options.last;
    final soap = card.lines.firstWhere((e) => e.item.name == 'Мыло');
    final credit = income.copyWith(
      kind: FlowKind.refund,
      refundOf: card.tx,
      merchant: 'Лента',
      date: DateTime(2026, 1, 6),
      totalMinor: soap.amount,
      accountId: card.accountId,
    );
    await ledger.save(
      credit.copyWith(
        receipt: true,
        items: [
          LineItem(
            name: soap.item.name,
            totalMinor: soap.amount,
            categoryId: soap.item.categoryId,
          ),
        ],
      ),
    );
    final after = await PaymentAllocations.refundable(db, cash.tx);
    expect(after.first.lines.single.item.name, 'Креветки');
    expect(after.last.available, 100000);
    expect(after.first.available, 150001 - soap.amount);
    await ledger.save(
      credit.copyWith(
        totalMinor: after.first.available,
        date: DateTime(2026, 1, 7),
      ),
    );
    final rest = await PaymentAllocations.refundable(db, sale.tx!);
    expect(rest.single.tx, cash.tx);
    await ledger.save(
      credit.copyWith(
        totalMinor: cash.available,
        accountId: cash.accountId,
        refundOf: cash.tx,
        date: DateTime(2026, 1, 8),
      ),
    );
    final report = await stats.report(period, now: asOf);
    expect(report.balance, 0);
    expect(report.expense, 0);
    expect(report.purchases, 1);
    expect(report.products.map((p) => p.minor), [0, 0]);
    expect(report.categoryTotals.map((c) => c.minor), [0, 0]);
    expect(await PaymentAllocations.refundable(db, sale.tx!), isEmpty);
  });
  test('a refund in a different month follows the original subscription even in older histories', () async {
    final original = income.copyWith(
      kind: FlowKind.expense,
      merchant: 'Подписка на музыку',
      totalMinor: 59990,
      subscription: true,
    );
    final payment = (await ledger.save(original)).tx!;
    final refund = (await ledger.save(
      original.copyWith(
        kind: FlowKind.refund,
        refundOf: payment,
        date: DateTime(2026, 2, 1),
        totalMinor: 12505,
        subscription: false,
      ),
    )).tx!;
    expect((await ledger.draftFor(refund)).subscription, isTrue);
    // 1.0.2 did not copy the subscription flag to a partial refund.
    await db.customStatement('UPDATE sf_ledger SET subscription=0 WHERE tx=?', [
      refund,
    ]);
    const filter = ReportFilter(subscriptionsOnly: true);
    final jan = await stats.report(period, filter: filter);
    final feb = await stats.report(period.shift(1), filter: filter);
    expect(jan.subscriptions, 59990);
    expect(feb.expense, -12505);
    expect(feb.subscriptions, -12505);
    expect(feb.income, 0);
    expect(feb.purchases, 0);
    expect((await ledger.draftFor(refund)).subscription, isTrue);
    expect(jan.expense + feb.expense, 47485);

    // Reclassifying the original must also reclassify the refund.
    final before = await ledger.draftFor(payment);
    await ledger.updatePayment(
      payment,
      before.copyWith(oneOff: true, subscription: false),
      expected: before,
    );
    final updated = await ledger.draftFor(refund);
    expect(updated.oneOff, isTrue);
    expect(updated.subscription, isFalse);
    expect(
      (await stats.report(period.shift(1), filter: filter)).entries,
      isEmpty,
    );
    expect(
      (await stats.report(
        period.shift(1),
        filter: const ReportFilter(skipOneOff: true),
      )).entries,
      isEmpty,
    );
    final changed = await ledger.draftFor(payment);
    await db.customStatement('UPDATE sf_ledger SET one_off=1 WHERE tx=?', [
      refund,
    ]);
    await ledger.updatePayment(
      payment,
      changed.copyWith(oneOff: false),
      expected: changed,
    );
    expect(
      (await stats.report(
        period.shift(1),
        filter: const ReportFilter(skipOneOff: true),
      )).expense,
      -12505,
    );
  });

  test(
    'a refunded split subscription reports the net cost on both accounts',
    () async {
      final sale = await ledger.save(purchase.copyWith(subscription: true));
      final options = await PaymentAllocations.refundable(db, sale.tx!);
      for (final option in options) {
        await ledger.save(
          income.copyWith(
            merchant: 'Лента',
            kind: FlowKind.refund,
            totalMinor: option.available,
            accountId: option.accountId,
            refundOf: option.tx,
            date: date.add(const Duration(days: 3)),
          ),
          confirmed: true,
          action: ImportAction.separate,
        );
      }
      const filter = ReportFilter(subscriptionsOnly: true);
      final report = await stats.report(period, filter: filter, now: asOf);
      expect(report.entries, hasLength(4));
      expect(report.purchases, 1);
      expect(report.expense, 0);
      expect(report.subscriptions, 0);
      expect(report.categoryTotals.every((e) => e.minor == 0), isTrue);
      expect(report.balance, 0);
    },
  );

  test(
    'one-off purchases and subscriptions are independently filtered',
    () async {
      await ledger.saveBatch([
        income,
        purchase.copyWith(oneOff: true),
        income.copyWith(
          kind: FlowKind.expense,
          merchant: 'Яндекс Плюс',
          totalMinor: 29900,
          subscription: true,
        ),
      ]);
      final report = await stats.report(
        period,
        filter: const ReportFilter(skipOneOff: true),
        now: asOf,
      );
      expect(report.income, 1000000);
      expect(report.subscriptions, 29900);
      expect(report.expense, 29900);
      expect(report.balance, 720099);
      expect(
        (await stats.report(
          period,
          filter: const ReportFilter(subscriptionsOnly: true),
        )).entries.single.title,
        'Яндекс Плюс',
      );
    },
  );
  test(
    'period shifts use real calendar boundaries and include last local day',
    () async {
      final leap = ReportWindow.forDate(DateTime(2024, 2));
      expect(leap.days, 29);
      expect(leap.shift(-1).start, DateTime(2024));
      expect(leap.shift(1).days, 31);
      expect(
        ReportWindow.forDate(DateTime(2025, 1, 1), WindowUnit.week).start,
        DateTime(2024, 12, 30),
      );
      final custom = ReportWindow.range(
        DateTime(2026, 1, 20),
        DateTime(2026, 1, 31),
      );
      expect(custom.shift(-1).days, 12);
      await ledger.saveBatch([
        income.copyWith(date: DateTime(2026, 1, 31, 23, 59, 59)),
        income.copyWith(date: DateTime(2026, 2, 1)),
      ]);
      expect((await stats.report(custom)).income, 1000000);
      expect((await stats.report(period)).timeline().last.income, 1000000);
    },
  );
  test(
    'price series, search and run rate exclude missing or non-posted entries',
    () async {
      await ledger.saveBatch([
        income,
        purchase,
        purchase.copyWith(
          date: DateTime(2026, 1, 18),
          items: const [
            LineItem(name: 'КРЕВЕТКИ', totalMinor: 250001, priceMinor: 250001),
          ],
        ),
      ]);
      final report = await stats.report(period, now: asOf);
      expect(report.products.first.count, 2);
      expect(report.products.first.firstPrice, 200001);
      expect(report.products.first.lastPrice, 250001);
      expect(report.priceHistory('креветки').length, 2);
      // 499998 + round(499998 × 5 / 26). Only round the final increment.
      expect(report.forecast(asOf), 596151);
      await db.customStatement(
        "UPDATE transactions SET status='P' WHERE type='I'",
      );
      final search = await stats.report(
        period,
        filter: const ReportFilter(query: 'кревет'),
        now: asOf,
      );
      expect(search.balance, -500002);
      expect(search.purchases, 2);
      expect(search.income, 0);
    },
  );
  test('empty dashboard offers no fictitious forecast and no events', () async {
    final report = await stats.report(period, now: asOf);
    expect(report.balance, 0);
    expect(report.entries, isEmpty);
    expect(report.expense, 0);
    expect(report.forecast(asOf), isNull);
    expect(
      (await db.firstRow('PRAGMA integrity_check'))!.data.values.single,
      'ok',
    );
  });
}
