import 'package:drift/drift.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'queries.dart';

typedef ProjectedItem = ({SfItem item, int amount});
typedef RefundOption = ({
  String tx,
  String accountId,
  String name,
  int available,
  List<ProjectedItem> lines,
});
typedef _Credit = ({String tx, String original, int amount});

/// Build both directions of the allocation from persisted integer amounts.
/// First allocate an itemized basket across payments. Then allocate refunds
/// against the *remaining* share of each payment, including prior periods.
class PaymentAllocations {
  PaymentAllocations(this.db);
  final AppDB db;

  final byTransaction = <String, List<ProjectedItem>>{};
  final outstanding = <String, List<ProjectedItem>>{};
  final _returned = <String, int>{};

  static Iterable<List<String>> _groups(Set<String> ids) sync* {
    final list = ids.toList();
    for (var i = 0; i < list.length; i += 400) {
      yield list.skip(i).take(400).toList();
    }
  }

  Future<void> load(Set<String> documents, Set<String> originals) async {
    final ids = documents.toSet();
    final credits = <_Credit>[];
    for (final group in _groups(originals)) {
      final marks = List.filled(group.length, '?').join(',');
      final rows = await db.rows('''
        SELECT l.tx,l.receipt_id,l.refund_of,t.valueMinor,source.receipt_id AS original_doc
        FROM sf_ledger l JOIN transactions t ON t.id=l.tx
        LEFT JOIN sf_ledger source ON source.tx=l.refund_of
        WHERE l.refund_of IN ($marks) AND l.kind='refund'
          AND (t.status IS NULL OR t.status NOT IN ('P','V'))
        ORDER BY t.date,t.rowid
      ''', group);
      for (final r in rows) {
        for (final key in ['receipt_id', 'original_doc']) {
          final id = r.readNullable<String>(key);
          if (id != null) ids.add(id);
        }
        credits.add((
          tx: r.read('tx'),
          original: r.read('refund_of'),
          amount: r.read('valueMinor'),
        ));
      }
    }
    for (final group in _groups(ids)) {
      await _distribute(group);
    }
    for (final id in originals) {
      outstanding[id] = [...?byTransaction[id]];
    }
    for (final credit in credits) {
      _returned[credit.original] = MinorUnits.sum([
        _returned[credit.original] ?? 0,
        credit.amount,
      ]);
      final rows = outstanding[credit.original]!;
      if (rows.isNotEmpty) _apply(credit, rows);
    }
  }

  Future<void> _distribute(List<String> ids) async {
    final marks = List.filled(ids.length, '?').join(',');
    final items = <String, List<SfItem>>{};
    final lines = await db.rows(
      'SELECT * FROM sf_items WHERE receipt_id IN ($marks) ORDER BY rowid',
      ids,
    );
    for (final row in lines) {
      final item = db.sfItems.map(row.data);
      (items[item.receiptId] ??= []).add(item);
    }
    final pay = await db.rows('''
      SELECT l.receipt_id,t.id,abs(t.valueMinor) AS amount FROM sf_ledger l
      JOIN transactions t ON t.id=l.tx WHERE l.receipt_id IN ($marks)
      ORDER BY l.receipt_id,t.rowid
    ''', ids);
    final grouped = <String, List<QueryRow>>{};
    for (final row in pay) {
      (grouped[row.read<String>('receipt_id')] ??= []).add(row);
    }
    for (final e in grouped.entries) {
      final basket = items[e.key] ?? [];
      if (basket.isEmpty) continue;
      final left = basket.map((i) => i.allocatedMinor).toList();
      final expected = MinorUnits.sum(
        e.value.map((p) => p.read<int>('amount')),
      );
      if (expected != MinorUnits.sum(left))
        throw const FormatException('integrity');
      for (final payment in e.value) {
        final amounts = e.value.length == 1
            ? left.toList()
            : MinorUnits.allocate(payment.read('amount'), left);
        byTransaction[payment.read<String>('id')] = [
          for (final (i, item) in basket.indexed)
            if (amounts[i] > 0) (item: item, amount: amounts[i]),
        ];
        for (var i = 0; i < left.length; i++) {
          left[i] -= amounts[i];
        }
      }
    }
  }

  void _apply(_Credit credit, List<ProjectedItem> rows) {
    final remaining = rows.map((p) => p.amount).toList();
    final details = byTransaction[credit.tx] ?? const <ProjectedItem>[];
    var requested = credit.amount;
    // Explicit line items take precedence. Do not spend the same line twice.
    for (final line in details) {
      var need = line.amount;
      for (var i = 0; i < rows.length && need > 0; i++) {
        if (rows[i].item.normalized != line.item.normalized) continue;
        final applied = need.clamp(0, remaining[i]);
        remaining[i] -= applied;
        need -= applied;
        requested -= applied;
      }
    }
    if (requested < 0 || requested > MinorUnits.sum(remaining))
      throw const FormatException('refund_excess');
    final rest = MinorUnits.allocate(requested, remaining);
    if (details.isEmpty) {
      // These amounts are a reporting projection only. Never write inferred
      // goods to a receipt without itemization.
      byTransaction[credit.tx] = [
        for (final (i, row) in rows.indexed)
          if (rest[i] > 0) (item: row.item, amount: rest[i]),
      ];
    }
    for (var i = 0; i < rows.length; i++) {
      rows[i] = (item: rows[i].item, amount: remaining[i] - rest[i]);
    }
  }

  static Future<List<RefundOption>> refundable(
    AppDB db,
    String tx,
  ) => db.transaction(() async {
    final rows = await db.rows(
      '''
      SELECT t.id,t.accountID,a.name,-t.valueMinor AS paid,l.receipt_id
      FROM transactions t JOIN accounts a ON t.accountID=a.id
      LEFT JOIN sf_ledger l ON l.tx=t.id
      WHERE (t.id=? OR l.receipt_id=(SELECT receipt_id FROM sf_ledger WHERE tx=?))
        AND a.currencyId='RUB' AND t.type='E' AND t.valueMinor<0 AND t.valueScale=100
        AND (t.status IS NULL OR t.status NOT IN ('P','V'))
      ORDER BY t.rowid
    ''',
      [tx, tx],
    );
    final allocations = PaymentAllocations(db);
    await allocations.load(
      {
        for (final row in rows)
          if (row.data['receipt_id'] != null) row.read<String>('receipt_id'),
      },
      {for (final row in rows) row.read<String>('id')},
    );
    final result = <RefundOption>[];
    for (final row in rows) {
      final id = row.read<String>('id');
      final amount = row.read<int>('paid') - (allocations._returned[id] ?? 0);
      if (amount <= 0) continue;
      result.add((
        tx: id,
        accountId: row.read('accountID'),
        name: row.read('name'),
        available: amount,
        lines: allocations.outstanding[id]!.where((e) => e.amount > 0).toList(),
      ));
    }
    return result;
  });
}
