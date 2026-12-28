import 'package:drift/drift.dart';

/// Rebuildable access paths for existing and new v15 files. They contain no
/// new data fields, so logical backups remain readable by earlier v15 apps.
const _paths = <String, String>{
  'sf_match_posting': 'transactions(valueMinor,type,date) WHERE valueScale=100 AND intervalPeriod IS NULL',
  'sf_month_posting':
      'transactions(date) WHERE isHidden=0 AND intervalPeriod IS NULL',
  'sf_refund_source': 'sf_ledger(refund_of) WHERE refund_of IS NOT NULL',
  'sf_import_posting': 'sf_imports(tx,batch_id) WHERE tx IS NOT NULL',
  'sf_inbox_receipt': 'sf_receipts(purchased DESC,id DESC)',
  'sf_inbox_history': 'sf_imports(created DESC,id DESC)',
  'sf_inbox_pending':
      "sf_imports(created DESC,id DESC) WHERE state IN ('review','failed')",
  'sf_import_candidate': 'sf_imports(candidate) WHERE candidate IS NOT NULL',
};

Future<void> ensureFinanceIndexes(GeneratedDatabase db) async {
  final installed = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type='index' AND name GLOB 'sf_*'",
      )
      .map((r) => r.read<String>('name'))
      .get();
  final missing = _paths.keys.toSet()..removeAll(installed);
  if (missing.isEmpty) return;
  await db.transaction(() async {
    for (final name in missing) {
      await db.customStatement(
        'CREATE INDEX IF NOT EXISTS $name ON ${_paths[name]}',
      );
    }
  });
}
