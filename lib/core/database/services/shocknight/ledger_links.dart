import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/account/account.dart';
import 'package:monekin/core/models/transaction/transaction_status.enum.dart';

import 'ledger_service.dart';
import 'queries.dart';

/// The upstream account, category, budget and bulk editors share the payment
/// table. Keep their changes atomic with the documents of those payments.
class LedgerLinks {
  const LedgerLinks(this.db);
  final AppDB db;

  Future<bool> hasLink(String tx) async =>
      await db.firstRow(
        'SELECT 1 FROM sf_ledger WHERE tx=? OR refund_of=? LIMIT 1',
        [tx, tx],
      ) !=
      null;

  Future<int> replace(TransactionInDB next) => db.transaction(() async {
    final link = await db.firstRow(
      '''
      SELECT l.receipt_id,l.refund_of,l.source,
        EXISTS(SELECT 1 FROM sf_ledger x WHERE x.refund_of=t.id) AS returned,
        EXISTS(SELECT 1 FROM sf_ledger x WHERE x.receipt_id=l.receipt_id AND x.tx!=t.id) AS split
      FROM transactions t LEFT JOIN sf_ledger l ON t.id=l.tx WHERE t.id=?
    ''',
      [next.id],
    );
    if (link == null) return 0;
    if (link.data['source'] != null || link.data['returned'] == 1) {
      final old = await (db.select(
        db.transactions,
      )..where((t) => t.id.equals(next.id))).getSingle();
      final split = link.data['split'] == 1;
      // Changing only one leg via a bulk editor must not invalidate allocation.
      if (split &&
          (next.date != old.date ||
              next.accountID != old.accountID ||
              next.isHidden != old.isHidden ||
              next.status != old.status ||
              next.valueMinor != old.valueMinor)) {
        throw const FormatException('split');
      }
      if (next.valueScale != old.valueScale ||
          next.valueMinor != old.valueMinor ||
          next.type != old.type ||
          next.accountID != old.accountID ||
          next.receivingAccountID != old.receivingAccountID ||
          next.valueInDestinyMinor != old.valueInDestinyMinor ||
          next.valueInDestinyScale != old.valueInDestinyScale ||
          next.intervalPeriod != old.intervalPeriod ||
          (next.status != old.status &&
              (next.status == TransactionStatus.voided ||
                  next.status == TransactionStatus.pending) &&
              (link.data['refund_of'] != null ||
                  link.data['returned'] == 1 ||
                  link.data['receipt_id'] != null))) {
        throw const FormatException('linked');
      }
      final name = next.title?.trim();
      if (name != null &&
          name.isNotEmpty &&
          name != old.title &&
          link.data['source'] != null) {
        await db.writeSql(
          db.sfLedger,
          'UPDATE sf_ledger SET merchant=? WHERE tx=?',
          [name, next.id],
        );
      }
      if (link.data['receipt_id'] != null && next.date != old.date) {
        await db.writeSql(
          db.sfReceipts,
          'UPDATE sf_receipts SET purchased=? WHERE id=?',
          [next.date.toIso8601String(), link.data['receipt_id']],
        );
      }
    }
    final result = await db.update(db.transactions).replace(next);
    db.markTablesUpdated([db.accounts]);
    return result ? 1 : 0;
  });

  Future<void> guardAccount(AccountInDB account) async {
    if (account.currencyId == 'RUB' && account.type == AccountType.money) {
      return;
    }
    if (await db.firstRow(
          '''
      SELECT 1 FROM transactions t JOIN sf_ledger l ON t.id=l.tx
      WHERE t.accountID=? OR t.receivingAccountID=? LIMIT 1
    ''',
          [account.id, account.id],
        ) !=
        null) {
      throw const FormatException('linked');
    }
  }

  /// Account removal is user-confirmed by the account screen. Never cascade
  /// from it into another account's portion of a split receipt.
  Future<int> removeAccount(String account) => db.transaction(() async {
    // A credit may arrive on a different account. Deleting its source
    // must not orphan it or remove a posting from the other account.
    if (await db.firstRow(
          '''
      SELECT 1 FROM sf_ledger l JOIN transactions sale ON sale.id=l.refund_of
        JOIN transactions credit ON credit.id=l.tx
      WHERE sale.accountID=? AND credit.accountID!=? LIMIT 1
      ''',
          [account, account],
        ) !=
        null) {
      throw const FormatException('has_refunds');
    }
    final receipts = await db.rows(
      '''
      SELECT DISTINCT l.receipt_id,
        EXISTS(SELECT 1 FROM sf_ledger x WHERE x.receipt_id=l.receipt_id AND x.tx!=t.id) AS split
      FROM transactions t JOIN sf_ledger l ON l.tx=t.id
      WHERE t.accountID=? AND l.receipt_id IS NOT NULL
    ''',
      [account],
    );
    if (receipts.any((r) => r.data['split'] == 1)) {
      throw const FormatException('split');
    }
    final n = await (db.delete(
      db.accounts,
    )..where((a) => a.id.equals(account))).go();
    if (n > 0) {
      for (final row in receipts) {
        await db.writeSql(db.sfReceipts, 'DELETE FROM sf_receipts WHERE id=?', [
          row.data['receipt_id'],
        ]);
      }
      db.markTablesUpdated({
        db.transactions,
        db.sfLedger,
        db.sfImports,
        db.sfItems,
        db.sfCards,
        db.sfClaims,
        db.sfSync,
      });
    }
    return n;
  });

  /// Delete a set in one transaction. If a split is only partly selected,
  /// no payment in the selection is removed.
  Future<void> deleteGroup(
    Iterable<String> keys,
    Future<int> Function(String) fallback,
  ) => db.transaction(() async {
    final selected = keys.toSet();
    if (selected.isEmpty) return;
    // Delete selected refunds first. The checks in removePayment and
    // removeReceipt still forbid partial selections and roll the group back.
    final remaining = <String>{};
    final ids = selected.toList();
    for (var i = 0; i < ids.length; i += 400) {
      final part = ids.skip(i).take(400).toList();
      final placeholders = List.filled(part.length, '?').join(',');
      final refunds = await db.rows(
        'SELECT tx FROM sf_ledger WHERE refund_of IS NOT NULL AND tx IN ($placeholders)',
        part,
      );
      remaining.addAll(refunds.map((e) => e.read<String>('tx')));
    }
    remaining.addAll(selected);
    final ledger = LedgerService(db);
    while (remaining.isNotEmpty) {
      final id = remaining.first;
      final row = await db.firstRow(
        'SELECT receipt_id FROM sf_ledger WHERE tx=?',
        [id],
      );
      final receipt = row?.readNullable<String>('receipt_id');
      if (receipt == null) {
        await fallback(id);
        remaining.remove(id);
        continue;
      }
      final joined = await db.rows(
        'SELECT tx FROM sf_ledger WHERE receipt_id=?',
        [receipt],
      );
      final ids = joined.map((e) => e.read<String>('tx')).toSet();
      if (!remaining.containsAll(ids)) throw const FormatException('split');
      await ledger.removeReceipt(receipt);
      remaining.removeAll(ids);
    }
  });
}
