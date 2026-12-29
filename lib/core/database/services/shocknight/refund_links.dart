import 'package:drift/drift.dart' show QueryRow;
import 'package:monekin/core/database/app_db.dart';

import 'queries.dart';

/// Positive postings are credits. Negative postings are original purchases.
/// A candidate is a payment, even if a single receipt spans several accounts.
typedef RefundPosting = ({
  String id,
  String title,
  String accountId,
  String account,
  DateTime date,
  int signedMinor,
  int available,
  String? inn,
  String? receipt,
  String? original,
  bool split,
});

typedef PurchasePage = ({List<RefundPosting> rows, bool more});

/// Match a credit already present in the statement to an existing purchase.
/// Only references change. Amounts, dates, bank identifiers and category
/// choices survive an unlink. All money is in kopecks.
class RefundLinks {
  const RefundLinks(this.db);
  final AppDB db;

  static const _select = '''
    SELECT t.id,t.accountID,t.date,t.valueMinor,a.name AS account,
      COALESCE(r.merchant,t.title,l.merchant,c.name,a.name) AS label,
      COALESCE(r.inn,l.inn) AS inn,l.receipt_id,l.refund_of,
      EXISTS(SELECT 1 FROM sf_ledger other
        WHERE other.receipt_id=l.receipt_id AND other.tx!=t.id) AS split,
      CASE WHEN t.valueMinor<0 THEN -t.valueMinor-(
        SELECT COALESCE(SUM(ct.valueMinor),0)
        FROM sf_ledger cr JOIN transactions ct ON ct.id=cr.tx
        WHERE cr.refund_of=t.id
      ) ELSE 0 END AS remaining
    FROM transactions t JOIN accounts a ON t.accountID=a.id
    LEFT JOIN sf_ledger l ON l.tx=t.id
    LEFT JOIN sf_receipts r ON r.id=l.receipt_id
    LEFT JOIN categories c ON c.id=t.categoryID
    WHERE a.currencyId='RUB' AND t.type='E' AND t.valueScale=100
      AND t.intervalPeriod IS NULL AND (t.status IS NULL OR t.status NOT IN ('P','V'))
  ''';

  static RefundPosting _read(QueryRow r) => (
    id: r.read('id'),
    title: r.read('label'),
    accountId: r.read('accountID'),
    account: r.read('account'),
    date: r.read<DateTime>('date').toLocal(),
    signedMinor: r.read('valueMinor'),
    available: r.read('remaining'),
    inn: r.readNullable('inn'),
    receipt: r.readNullable('receipt_id'),
    original: r.readNullable('refund_of'),
    split: r.data['split'] == 1,
  );

  Future<RefundPosting> _get(
    String id, {
    bool visible = true,
    bool credit = false,
  }) async {
    final row = await db.firstRow(
      '$_select AND t.id=? ${visible ? ' AND t.isHidden=0' : ''} '
      '${credit ? " AND t.valueMinor>0 AND l.kind='refund'" : ' AND t.valueMinor<0'}',
      [id],
    );
    if (row == null) throw const FormatException('changed');
    return _read(row);
  }

  Future<RefundPosting> credit(String id) =>
      _get(id, credit: true, visible: false);

  /// For a split receipt show credits for *all* its payments.
  Future<List<RefundPosting>> forPurchase(String id) async => (await db.rows(
    '''
    $_select AND t.valueMinor>0 AND l.kind='refund' AND t.isHidden=0
    AND (l.refund_of=? OR l.refund_of IN (
      SELECT tx FROM sf_ledger WHERE receipt_id=(SELECT receipt_id FROM sf_ledger WHERE tx=?)))
    ORDER BY t.date DESC,t.id DESC
  ''',
    [id, id],
  )).map(_read).toList();

  static DateTime _end(DateTime d) => DateTime(d.year, d.month, d.day + 1);

  Future<PurchasePage> purchases(
    RefundPosting refund, {
    String query = '',
    RefundPosting? after,
    int size = 40,
  }) async {
    if (refund.signedMinor <= 0 || refund.original != null) {
      throw const FormatException('changed');
    }
    if (refund.split) throw const FormatException('split');
    if (size < 1 || size > 100 || query.length > 150) {
      throw const FormatException('length');
    }
    final term = query.trim().toLowerCase().replaceAll('ё', 'е');
    final where = <String>[
      't.date<?',
      't.isHidden=0',
      't.valueMinor<=?',
      'remaining>=?',
    ];
    final args = <Object?>[
      _end(refund.date),
      -refund.signedMinor,
      refund.signedMinor,
    ];
    if (after != null) {
      where.add('(t.date,t.id)<(?,?)');
      args.addAll([after.date, after.id]);
    }
    if (term.isNotEmpty) {
      // SQLite's built-in lower() only handles ASCII. Use Drift's literal
      // containment function, with no executable patterns from the caller.
      String name(String column) =>
          "moor_contains(replace(replace($column,'ё','е'),'Ё','Е'),?)";
      final fields = [
        name('COALESCE(r.merchant,t.title,l.merchant,c.name,a.name)'),
        name('a.name'),
        'EXISTS(SELECT 1 FROM sf_items i WHERE i.receipt_id=l.receipt_id AND ${name('i.name')})',
      ];
      args.addAll([term, term, term]);
      try {
        final value = MinorUnits.parse(term);
        fields.add('(-t.valueMinor=? OR r.total_minor=?)');
        args.addAll([value, value]);
      } on FormatException {
        // A non-numeric term is still a valid shop, account or item name.
      }
      where.add('(${fields.join(' OR ')})');
    }
    final rows = await db.rows(
      '''
      $_select AND ${where.join(' AND ')}
      ORDER BY t.date DESC,t.id DESC LIMIT ?
    ''',
      [...args, size + 1],
    );
    return (
      rows: rows.take(size).map(_read).toList(),
      more: rows.length > size,
    );
  }

  /// The preview becomes stale if another import, refund, account or date
  /// changes while the owner is considering the confirmation dialog.
  Future<void> connect(RefundPosting refund, RefundPosting purchase) =>
      db.transaction(() async {
        if (refund.original != null ||
            await _get(refund.id, credit: true) != refund ||
            await _get(purchase.id) != purchase) {
          throw const FormatException('changed');
        }
        if (refund.split) throw const FormatException('split');
        if (!purchase.date.isBefore(_end(refund.date)) ||
            purchase.available < refund.signedMinor) {
          throw const FormatException('refund_excess');
        }
        await _set(refund, purchase);
      });

  /// Called after the owner has approved the merge of a refund draft and a
  /// statement line. Never move a previously linked return to another sale.
  Future<void> connectExisting(String creditId, String saleId) =>
      db.transaction(() async {
        final refund = await credit(creditId);
        if (refund.original == saleId) return;
        if (refund.original != null) throw const FormatException('link');
        await connect(refund, await _get(saleId));
      });

  Future<void> disconnect(RefundPosting refund) => db.transaction(() async {
    if (refund.original == null || refund != await credit(refund.id)) {
      throw const FormatException('changed');
    }
    if (refund.split) throw const FormatException('split');
    await _set(refund, null);
  });

  Future<void> _set(RefundPosting refund, RefundPosting? sale) async {
    final written = await db.writeSql(
      db.sfLedger,
      'UPDATE sf_ledger SET refund_of=? WHERE tx=? AND refund_of IS ?',
      [sale?.id, refund.id, refund.original],
    );
    if (written != 1) throw const FormatException('changed');
    if (refund.receipt != null) {
      final documents = await db.writeSql(
        db.sfReceipts,
        'UPDATE sf_receipts SET original_id=? WHERE id=? AND refund=1',
        [sale?.receipt, refund.receipt],
      );
      if (documents != 1) throw const FormatException('changed');
    }
    db.markTablesUpdated([db.transactions, db.sfItems]);
  }
}
