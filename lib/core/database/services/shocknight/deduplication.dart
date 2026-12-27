import 'package:drift/drift.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'queries.dart';

enum MatchType { fresh, identical, attach, possible, conflict }

typedef LedgerMatch = ({MatchType type, String? tx, String? reason});

/// Match strong evidence before considering similar names. A likely match
/// never silently combines two card payments or two different fiscal receipts.
class Deduplication {
  const Deduplication(this.db);
  final AppDB db;

  static String canonicalMerchant(String name) {
    final parts = normalizeName(name)
        .split(' ')
        .where(
          (p) =>
              p.isNotEmpty &&
              !const {
                'ooo',
                'ооо',
                'пао',
                'оао',
                'ао',
                'ип',
                'магазин',
                'торговый',
                'оплата',
                'операция',
                'покупка',
                'картой',
                'в',
                'на',
                'за',
                'г',
                'rus',
                'russia',
                'moskva',
                'moscow',
                'москва',
                'супермаркет',
                'платеж',
                'чек',
                'кассовый',
              }.contains(p) &&
              !RegExp(r'^\d+$').hasMatch(p),
        )
        .map(
          (p) =>
              const {
                'lenta': 'лента',
                'magnit': 'магнит',
                'ozon': 'озон',
                'pyaterochka': 'пятерочка',
                'perekrestok': 'перекресток',
                'lukoil': 'лукойл',
                'yandex': 'яндекс',
                'market': 'маркет',
                'wildberries': 'вайлдберриз',
              }[p] ??
              p,
        );
    return parts.join(' ');
  }

  static double similarity(String first, String second) {
    final a = canonicalMerchant(first);
    final b = canonicalMerchant(second);
    if (a.isEmpty || b.isEmpty) return 0;
    if (a == b) return 1;
    if (a.length >= 5 &&
        b.length >= 5 &&
        (' $a '.contains(' $b ') || ' $b '.contains(' $a '))) {
      return .9;
    }
    Set<String> pairs(String value) => {
      for (int i = 1; i < value.length; i++) value.substring(i - 1, i + 1),
    };
    final p = pairs(a), q = pairs(b);
    if (p.isEmpty || q.isEmpty) return 0;
    return 2 * p.intersection(q).length / (p.length + q.length);
  }

  Future<LedgerMatch> check(
    FinanceDraft d,
    String account, {
    bool partial = false,
  }) async {
    final identities = partial ? <String>[] : d.claims(account);
    if (identities.isNotEmpty) {
      final marks = List.filled(identities.length, '?').join(',');
      // Before 1.0.1 a padded document number produced a different
      // fingerprint. Match the receipt itself too, without rewriting history.
      // Select its original claim owner for split payments.
      const legacy = '''
        UNION ALL
        SELECT (SELECT l.tx FROM sf_ledger l
                WHERE l.receipt_id=f.id
                ORDER BY EXISTS(SELECT 1 FROM sf_claims c
                  WHERE c.tx=l.tx AND c.fingerprint LIKE 'fiscal:%') DESC,
                  l.rowid LIMIT 1)
        FROM sf_receipts f WHERE f.fn=? AND f.fd IS NOT NULL AND f.fp IS NOT NULL
          AND ltrim(f.fd,'0')=ltrim(?,'0') AND ltrim(f.fp,'0')=ltrim(?,'0')
      ''';
      final hits = await db.rows(
        '''
        SELECT t.id,t.valueMinor,t.type,t.accountID,l.receipt_id,r.total_minor,r.fn,r.fd,r.fp,r.inn
        FROM transactions t LEFT JOIN sf_ledger l ON l.tx=t.id
        LEFT JOIN sf_receipts r ON r.id=l.receipt_id
        WHERE t.id IN (SELECT tx FROM sf_claims WHERE fingerprint IN ($marks)
          ${d.fiscal ? legacy : ''})
      ''',
        [
          ...identities,
          if (d.fiscal) ...[d.fn, d.fd, d.fp],
        ],
      );
      if (hits.length > 1) {
        return (type: MatchType.conflict, tx: null, reason: 'conflicting_ids');
      }
      if (hits.isNotEmpty) {
        final row = hits.first;
        final tx = row.read<String>('id');
        final amount = row.read<int>('valueMinor');
        final wholeReceipt = d.hasReceipt && row.data['total_minor'] != null;
        final consistent =
            row.read<String>('type') == dbKind(d.kind) &&
            (wholeReceipt
                ? row.data['total_minor'] == d.totalMinor &&
                      (amount < 0) == (d.signedMinor < 0)
                : amount == d.signedMinor) &&
            !conflictingFields(d, row);
        return (
          type: consistent ? MatchType.identical : MatchType.conflict,
          tx: tx,
          reason: consistent ? 'strong_id' : 'different_amount',
        );
      }
    }
    final candidates = await db.rows(
      '''
      SELECT t.id,t.accountID,t.title,t.notes,t.date,t.receivingAccountID,
        l.receipt_id,l.refund_of,l.source,l.merchant,l.inn,r.fn,r.fd,r.fp,
        EXISTS(SELECT 1 FROM sf_claims s WHERE s.tx=t.id AND s.fingerprint LIKE 'bank:%') AS bank_seen
      FROM transactions t JOIN accounts a ON a.id=t.accountID
      LEFT JOIN sf_ledger l ON l.tx=t.id
      LEFT JOIN sf_receipts r ON r.id=l.receipt_id
      WHERE t.valueMinor=? AND t.valueScale=100 AND a.currencyId='RUB' AND t.type=?
        AND t.intervalPeriod IS NULL AND (t.status IS NULL OR t.status NOT IN ('V','P'))
        AND t.date>=? AND t.date<? ORDER BY t.date DESC
    ''',
      [
        d.signedMinor,
        dbKind(d.kind),
        d.date.subtract(const Duration(days: 2)),
        d.date.add(const Duration(days: 2)),
      ],
    );
    final matches = <({String id, double score, bool attach})>[];
    for (final row in candidates) {
      if (differentFiscal(d, row)) continue;
      if (d.refundOf != null &&
          row.data['refund_of'] != null &&
          row.data['refund_of'] != d.refundOf) {
        continue;
      }
      if (d.kind == FlowKind.transfer &&
          (row.data['receivingAccountID'] != d.destinationId ||
              row.data['accountID'] != account)) {
        continue;
      }
      if (d.bankId != null && row.data['bank_seen'] == 1) continue;
      final prior = row.read<DateTime>('date').toLocal();
      final date = d.date.toLocal();
      final seconds = prior.difference(date).inSeconds.abs();
      final sameDay =
          prior.year == date.year &&
          prior.month == date.month &&
          prior.day == date.day;
      if (!sameDay && seconds > 1800) continue;
      final sameAccount = row.data['accountID'] == account;
      if (partial && !sameAccount) continue;
      final inn = d.inn;
      final other = row.data['inn'];
      if (inn != null && other != null && inn != other) continue;
      final sameInn = inn != null && inn == other;
      final score = similarity(
        d.merchant,
        (row.data['merchant'] ?? row.data['title'] ?? row.data['notes'] ?? '')
            as String,
      );
      // A date-only statement imports at midnight. Older databases cannot
      // distinguish this from a true 00:00:00 movement. Let the owner verify
      // either case instead of linking a late-night payment automatically.
      final hasTime = prior.hour != 0 || prior.minute != 0 || prior.second != 0;
      final withinMinutes = !d.dateOnly && hasTime && seconds <= 300;
      final isBankToReceipt =
          d.hasReceipt &&
          row.data['receipt_id'] == null &&
          row.data['source'] == 'bank';
      final isReceiptToBank =
          d.source == DraftSource.bank &&
          row.data['receipt_id'] != null &&
          row.data['bank_seen'] == 0;
      final complementary = isBankToReceipt || isReceiptToBank;
      if (!sameInn &&
          score < .55 &&
          !(withinMinutes && sameAccount && (complementary || seconds <= 60))) {
        continue;
      }
      matches.add((
        id: row.read<String>('id'),
        score:
            (sameInn ? 2 : 0) +
            score +
            (sameAccount ? 1 : 0) +
            (withinMinutes ? 1 : 0),
        attach:
            complementary &&
            sameAccount &&
            withinMinutes &&
            (sameInn || score == 1) &&
            (d.kind != FlowKind.transfer),
      ));
    }
    if (matches.isEmpty) return (type: MatchType.fresh, tx: null, reason: null);
    matches.sort((a, b) => b.score.compareTo(a.score));
    if (matches.length == 1 && matches.single.attach) {
      return (
        type: MatchType.attach,
        tx: matches.single.id,
        reason: 'bank_receipt',
      );
    }
    return (
      type: MatchType.possible,
      tx: matches.first.id,
      reason: matches.length == 1 ? 'similar' : 'multiple',
    );
  }

  static bool _contradiction(FinanceDraft d, QueryRow row) =>
      (d.fn != null && row.data['fn'] != null && row.data['fn'] != d.fn) ||
      (d.fd != null &&
          row.data['fd'] != null &&
          !sameFiscalNumber(row.readNullable('fd'), d.fd)) ||
      (d.fp != null &&
          row.data['fp'] != null &&
          !sameFiscalNumber(row.readNullable('fp'), d.fp));

  // Distinct complete fiscal documents establish different purchases.
  // An incomplete ID is not proof of a separate purchase, but conflicting
  // individual fields must never be merged or registered as new claims.
  static bool differentFiscal(FinanceDraft d, QueryRow row) =>
      d.fiscal &&
      row.data['fn'] != null &&
      row.data['fd'] != null &&
      row.data['fp'] != null &&
      _contradiction(d, row);

  static bool conflictingFields(FinanceDraft d, QueryRow row) =>
      _contradiction(d, row) ||
      (d.inn != null && row.data['inn'] != null && row.data['inn'] != d.inn);

  static String dbKind(FlowKind kind) => switch (kind) {
    FlowKind.transfer => 'T',
    FlowKind.income => 'I',
    _ => 'E',
  };
}
