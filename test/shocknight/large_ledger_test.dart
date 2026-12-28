import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/shocknight/deduplication.dart';
import 'package:monekin/core/database/services/shocknight/history_service.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/queries.dart';
import 'package:monekin/core/database/utils/finance_indexes.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'database_fixture.dart';

Future<void> fill(AppDB db, int n) async {
  // Synthetic history across five complete years, in a real SQLite database.
  await db.customStatement(
    '''
    WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<?)
    INSERT INTO transactions (id,date,accountID,valueMinor,valueScale,title,type,categoryID,valueInDestinyScale)
    SELECT 'legacy-'||i,
        strftime('%Y-%m-%dT%H:%M:%f','2020-01-01','+'||(i%1826)||' days','+8 hours') || '+00:00',
        'sf-card',-10000-i,100,'Лента','E','2',100
    FROM n
  ''',
    [n],
  );
}

void main() {
  const benchmark = bool.fromEnvironment('SHOCKNET_BENCHMARK');
  final date = DateTime(2026, 1, 7, 10, 30);
  final purchase = FinanceDraft(
    merchant: 'Лента',
    date: date,
    source: DraftSource.bank,
    bankId: 'bank-test',
    totalMinor: 250055,
    categoryId: '2',
    accountId: 'sf-card',
  );

  test('existing v15 rows and backup fingerprint survive atomic index creation and reopening', () async {
    final db = await financeFixture();
    addTearDown(db.close);
    await fill(db, 150);
    final batch = await LedgerService(db).saveBatch([purchase]);
    final history = HistoryService(db);
    final before = await history.snapshot();
    await ensureFinanceIndexes(db);
    final version = (await db.firstRow('PRAGMA schema_version'))!.data;
    await ensureFinanceIndexes(db);
    expect((await db.firstRow('PRAGMA schema_version'))!.data, version);
    expect((await history.snapshot()).fingerprint, before.fingerprint);
    expect(await db.rows('PRAGMA foreign_key_check'), isEmpty);
    await history.check();
    expect(
      (await Deduplication(db).check(purchase, 'sf-card')).type,
      MatchType.identical,
    );
    expect(await LedgerService(db).undoStatement(batch.id), 1);
    expect((await history.snapshot()).payments, 150);
  });

  test('lookups stay indexed with a long statement and preserve the original result', () async {
    final db = await financeFixture();
    addTearDown(db.close);
    const n = benchmark ? 50000 : 10000;
    await fill(db, n);
    await LedgerService(db).save(purchase);
    final receipt = purchase.copyWith(
      bankId: null,
      source: DraftSource.file,
      receipt: true,
    );
    final match = Deduplication(db);
    final stats = AnalyticsService(db);
    final period = ReportWindow.forDate(date);
    Future<int> measure() async {
      final watch = Stopwatch()..start();
      for (var i = 0; i < (benchmark ? 250 : 10); i++) {
        final result = await match.check(receipt, 'sf-card');
        expect(result.type, MatchType.attach);
      }
      return watch.elapsedMilliseconds;
    }

    final before = await measure();
    final indexTime = Stopwatch()..start();
    await ensureFinanceIndexes(db);
    indexTime.stop();
    final indexed = await measure();
    final aggregation = Stopwatch()..start();
    final report = await stats.report(
      period,
      now: date.add(const Duration(seconds: 1)),
    );
    aggregation.stop();
    expect(report.expense, 250055);
    expect(report.purchases, 1);
    expect(report.balance, -(n * 10000 + (n * (n + 1) ~/ 2) + 250055));
    Future<void> plan(String sql, String index) async {
      final details = (await db.rows('EXPLAIN QUERY PLAN $sql'))
          .map((r) => r.read<String>('detail'))
          .join(' ');
      expect(details, contains(index));
    }

    await plan(
      "SELECT id FROM transactions WHERE valueMinor=-250055 AND type='E' AND valueScale=100 AND intervalPeriod IS NULL AND date>='2026' AND date<'2027' ORDER BY date DESC",
      'sf_match_posting',
    );
    await plan(
      "SELECT id FROM transactions WHERE isHidden=0 AND intervalPeriod IS NULL AND date>='2026' AND date<'2027' ORDER BY date DESC,rowid DESC",
      'sf_month_posting',
    );
    await plan(
      "SELECT tx FROM sf_ledger WHERE refund_of='sample'",
      'sf_refund_source',
    );
    await plan(
      "SELECT batch_id FROM sf_imports WHERE tx='sample'",
      'sf_import_posting',
    );
    await plan(
      "SELECT id FROM sf_imports WHERE candidate='sample'",
      'sf_import_candidate',
    );
    if (benchmark) {
      debugPrint(
        'Synthetic: $n rows. 250 matches ${before}ms before, ${indexed}ms after, creation ${indexTime.elapsedMilliseconds}ms, monthly report with all balances ${aggregation.elapsedMilliseconds}ms.',
      );
    }
  });
}
