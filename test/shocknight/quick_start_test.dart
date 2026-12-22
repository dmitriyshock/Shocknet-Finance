import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/services/shocknight/documents.dart';

import 'database_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'the quick-start JSON imports once, reconciles and can be removed entirely',
    () async {
      final bytes = await File('docs/examples/receipt.json').readAsBytes();
      final db = await financeFixture();
      addTearDown(db.close);
      final drafts = await const DeviceDocuments().receipts(
        DocumentInput(bytes),
      );
      final ledger = LedgerService(db);
      final first = await ledger.save(drafts.single, confirmed: true);
      expect(first.state, ImportState.imported);
      expect(
        (await ledger.save(drafts.single, confirmed: true)).state,
        ImportState.duplicate,
      );
      final report = await AnalyticsService(db)
          .report(ReportWindow.forDate(drafts.single.date));
      expect(report.purchases, 1);
      expect(report.expense, 250000);
      expect(
        report.categoryTotals.map((c) => c.minor),
        unorderedEquals([200000, 50000]),
      );
      await ledger.removeReceipt(
        (await db.select(db.sfReceipts).get()).single.id,
      );
      expect(await db.select(db.sfItems).get(), isEmpty);
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );
}
