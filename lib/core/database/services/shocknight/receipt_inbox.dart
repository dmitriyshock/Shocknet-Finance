import 'package:monekin/core/database/app_db.dart';

import 'queries.dart';

enum InboxTab { receipts, review, history }

typedef ReceiptSummary = ({
  String tx,
  String name,
  String source,
  DateTime date,
  int total,
  int count,
  bool refund,
});

typedef InboxCursor = ({String timestamp, String id});

typedef InboxPage = ({
  List<ReceiptSummary> receipts,
  List<SfImport> events,
  int pending,
  InboxCursor? next,
});

/// Pages are ordered by the original timestamp and a unique stable tie-breaker.
/// The UI never needs the JSON of a draft until a review is opened.
class ReceiptInbox {
  const ReceiptInbox(this.db);
  final AppDB db;

  static const _pending = "state IN ('review','failed')";

  Future<InboxPage> page({
    InboxTab tab = InboxTab.receipts,
    String query = '',
    InboxCursor? after,
    int size = 40,
  }) async {
    if (size < 1 || size > 100) throw RangeError.range(size, 1, 100);
    if (query.length > 200) throw const FormatException('length');
    final term = query.trim().toLowerCase().replaceAll('ё', 'е');
    final clauses = <String>[];
    final params = <Object?>[];
    final receipt = tab == InboxTab.receipts;
    final stamp = receipt ? 'r.purchased' : 'created';
    final id = receipt ? 'r.id' : 'id';
    if (after != null) {
      clauses.add('($stamp,$id)<(?,?)');
      params.addAll([after.timestamp, after.id]);
    }
    if (tab == InboxTab.review) clauses.add(_pending);
    if (receipt) {
      clauses.add('EXISTS (SELECT 1 FROM sf_ledger l WHERE l.receipt_id=r.id)');
    }
    if (term.isNotEmpty) {
      if (receipt) {
        final options = [
          _contains('r.merchant'),
          '''EXISTS(SELECT 1 FROM sf_items i WHERE i.receipt_id=r.id
            AND (instr(i.normalized,?)>0 OR ${_contains('i.name')}))''',
        ];
        params.addAll([term, term, term]);
        if (RegExp(r'^\d+$').hasMatch(term)) {
          for (final field in ['inn', 'fn', 'fd', 'fp']) {
            options.add('instr(r.$field,?)>0');
            params.add(term);
          }
        }
        if (RegExp(r'^\d{1,4}[-./]\d{1,2}([./-]\d{2,4})?$').hasMatch(term)) {
          options.add(
            '''(instr(substr(r.purchased,1,10),?)>0 OR
            instr(substr(r.purchased,9,2)||'.'||substr(r.purchased,6,2)||'.'||substr(r.purchased,1,4),?)>0)''',
          );
          params.addAll([term, term.replaceAll('/', '.')]);
        }
        try {
          final total = MinorUnits.parse(term);
          options.add('r.total_minor=?');
          params.add(total);
        } on FormatException {
          // A shop, product or fiscal reference does not have to be a number.
        }
        clauses.add('(${options.join(' OR ')})');
      } else {
        clauses.add(_contains('subject'));
        params.add(term);
      }
    }
    final tail =
        '''
      ${clauses.isEmpty ? '' : 'WHERE ${clauses.join(' AND ')}'}
      ORDER BY $stamp DESC,$id DESC LIMIT ?
    ''';
    params.add(size + 1);
    final rows = await db.rows(
      receipt
          ? '''
       SELECT r.id,r.merchant,r.purchased,r.total_minor,r.refund,r.source,
         (SELECT COUNT(*) FROM sf_items i WHERE i.receipt_id=r.id) AS amount,
         (SELECT MIN(l.tx) FROM sf_ledger l WHERE l.receipt_id=r.id) AS tx
       FROM sf_receipts r $tail
    '''
          : '''
       SELECT id,source,account_key,message_id,created,subject,reason,state,
           NULL AS payload,tx,candidate,batch_id FROM sf_imports $tail
    ''',
      params,
    );
    final visible = rows.take(size);
    final pending = (await db.firstRow(
      'SELECT COUNT(*) AS n FROM sf_imports WHERE $_pending',
    ))!.read<int>('n');
    return (
      receipts: [
        if (receipt)
          for (final r in visible)
            (
              tx: r.read<String>('tx'),
              name: r.read<String>('merchant'),
              source: r.read<String>('source'),
              date: DateTime.parse(r.read<String>('purchased')).toLocal(),
              total: r.read<int>('total_minor'),
              count: r.read<int>('amount'),
              refund: r.read<int>('refund') == 1,
            ),
      ],
      events: [
        if (!receipt)
          for (final r in visible) db.sfImports.map(r.data),
      ],
      pending: pending,
      next: rows.length <= size
          ? null
          : (
              timestamp: rows[size - 1].read<String>(
                receipt ? 'purchased' : 'created',
              ),
              id: rows[size - 1].read<String>('id'),
            ),
    );
  }

  /// Drift's native extension folds Cyrillic case. A bound string stays
  /// literal, including percent signs, quotes and underscores.
  static String _contains(String column) =>
      "moor_contains(replace(replace($column,'ё','е'),'Ё','Е'),?)";
}
