import 'dart:convert';

import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'category_matcher.dart';
import 'deduplication.dart';
import 'queries.dart';
import 'refund_links.dart';

enum ImportAction { automatic, separate, link }

enum ImportState { imported, linked, duplicate, review, ignored }

typedef ImportResult = ({ImportState state, String? tx, String? reason});
typedef BatchResult = ({String id, List<ImportResult> entries});

/// All writers, including the mail worker, use a single transaction for
/// payments, item allocations, strong identifiers and the audit trail.
class LedgerService {
  LedgerService(this.db) : dedup = Deduplication(db);
  static final instance = LedgerService(AppDB.instance);
  final AppDB db;
  final Deduplication dedup;

  Future<ImportResult> save(
    FinanceDraft draft, {
    ImportAction action = ImportAction.automatic,
    bool confirmed = false,
    String? linkTo,
    String? reviewId,
  }) async => (await saveBatch(
    [draft],
    confirmed: confirmed,
    action: action,
    linkTo: linkTo,
    reviewId: reviewId,
  )).entries.single;

  Future<BatchResult> saveBatch(
    List<FinanceDraft> drafts, {
    bool confirmed = false,
    ImportAction action = ImportAction.automatic,
    String? linkTo,
    String? reviewId,
  }) async {
    if (drafts.isEmpty ||
        drafts.length > 10000 ||
        (drafts.length > 1 && (reviewId != null || linkTo != null)) ||
        (action != ImportAction.automatic && !confirmed) ||
        (action == ImportAction.link && linkTo == null)) {
      throw const FormatException('batch');
    }
    return db.transaction(() async {
      final id = newId();
      // Acquire the SQLite write lock before reading competing claims.
      await db.writeSql(
        db.sfBatches,
        'INSERT INTO sf_batches(id,source,created) VALUES(?,?,?)',
        [id, drafts.first.source.name, utcNow()],
      );
      final matcher = await CategoryMatcher.load(db);
      final results = <ImportResult>[];
      for (final raw in drafts) {
        raw.validate(confirmed: true);
        final classified = matcher.classify(raw);
        results.add(
          await _save(classified, id, confirmed, action, linkTo, reviewId),
        );
      }
      return (id: id, entries: results);
    });
  }

  Future<String> defaultAccount() async {
    final account = await db.firstRow('''
      SELECT id FROM accounts WHERE type='money' AND isSaving=0 AND currencyId='RUB' AND closingDate IS NULL
      ORDER BY displayOrder,name LIMIT 1
    ''');
    if (account == null) throw const FormatException('account');
    return account.read<String>('id');
  }

  /// Inclusive civil dates match the posting rules, including the final
  /// calendar day of an account closed after a historical purchase.
  Future<Map<String, String>> eligibleAccounts(
    DateTime date, {
    bool transfer = false,
  }) async {
    final day = date.toLocal();
    final rows = await db.rows(
      '''
      SELECT id,name FROM accounts WHERE type='money' AND currencyId='RUB'
        AND (? OR isSaving=0) AND date<? AND (closingDate IS NULL OR closingDate>=?)
      ORDER BY displayOrder,name
    ''',
      [
        transfer,
        DateTime(day.year, day.month, day.day + 1),
        DateTime(day.year, day.month, day.day),
      ],
    );
    return {
      for (final row in rows) row.read<String>('id'): row.read<String>('name'),
    };
  }

  Future<void> _validateAccount(
    String id,
    DateTime date, {
    bool transfer = false,
  }) async {
    final row = await db.firstRow(
      'SELECT date,closingDate,currencyId,isSaving,type FROM accounts WHERE id=?',
      [id],
    );
    if (row == null ||
        row.data['currencyId'] != 'RUB' ||
        row.data['type'] != 'money' ||
        (!transfer && row.data['isSaving'] == 1)) {
      throw const FormatException('account');
    }
    final open = row.read<DateTime>('date').toLocal();
    final close = row.readNullable<DateTime>('closingDate')?.toLocal();
    if (date.isBefore(DateTime(open.year, open.month, open.day)) ||
        (close != null &&
            !date.isBefore(DateTime(close.year, close.month, close.day + 1)))) {
      throw const FormatException('account_date');
    }
  }

  Future<ImportResult> _save(
    FinanceDraft original,
    String batch,
    bool confirmed,
    ImportAction action,
    String? linkTo,
    String? reviewId,
  ) async {
    var d = original;
    if (reviewId != null) {
      final pending = await db.firstRow(
        "SELECT * FROM sf_imports WHERE id=? AND state IN ('review','failed')",
        [reviewId],
      );
      if (pending == null) throw const FormatException('review_closed');
      d = d.copyWith(
        gmailAccount: pending.readNullable<String>('account_key'),
        messageId: pending.readNullable<String>('message_id'),
      );
    } else if (d.messageId != null) {
      final seen = await db.firstRow(
        'SELECT tx,state FROM sf_imports WHERE account_key=? AND message_id=?',
        [d.gmailAccount, d.messageId],
      );
      if (seen != null && seen.data['state'] != 'failed') {
        return (
          state: ImportState.duplicate,
          tx: seen.readNullable<String>('tx'),
          reason: 'message_id',
        );
      }
    }
    final account =
        d.payments.firstOrNull?.accountId ??
        d.accountId ??
        await defaultAccount();
    d = d.copyWith(accountId: account);
    final payments = d.payments.isEmpty
        ? [Payment(account, d.totalMinor)]
        : d.payments;
    Future<ImportResult> review(String reason, [String? tx]) async {
      await _history(
        d,
        batch,
        'review',
        candidate: tx,
        reason: reason,
        reviewId: reviewId,
      );
      return (state: ImportState.review, tx: tx, reason: reason);
    }

    final check = await dedup.check(d, account);
    if (check.type == MatchType.conflict) {
      return review(check.reason!, check.tx);
    }
    // Even an exact match cannot give an unverified email authority
    // to attach a new file, message or fiscal claim to an existing payment.
    if (!confirmed && (d.needsReview || d.requiresAmountCheck)) {
      return review(d.requiresAmountCheck ? 'amount' : 'uncertain', check.tx);
    }
    if (check.type == MatchType.identical) {
      final tx = check.tx!;
      final upgraded =
          !d.requiresAmountCheck &&
          await _enrich(tx, d, batch, confirmed, onlyMatching: true);
      await _claim(d, account, tx, batch);
      await _history(
        d,
        batch,
        upgraded ? 'imported' : 'duplicate',
        tx: tx,
        reason: upgraded ? 'enriched' : check.reason,
        reviewId: reviewId,
      );
      return (
        state: upgraded ? ImportState.linked : ImportState.duplicate,
        tx: tx,
        reason: upgraded ? 'enriched' : check.reason,
      );
    }
    if (d.categoryId == null && d.kind != FlowKind.transfer) {
      return review('category');
    }
    if (d.kind == FlowKind.transfer && d.destinationId == account) {
      throw const FormatException('transfer');
    }
    for (final p in payments) {
      await _validateAccount(
        p.accountId,
        d.date,
        transfer: d.kind == FlowKind.transfer,
      );
    }
    if (d.kind == FlowKind.transfer) {
      await _validateAccount(d.destinationId!, d.date, transfer: true);
    }
    if (d.refundOf != null) {
      if (d.kind != FlowKind.refund || d.payments.length > 1) {
        throw const FormatException('refund');
      }
      final matchingCredit = action == ImportAction.link
          ? linkTo
          : check.type == MatchType.attach && action == ImportAction.automatic
          ? check.tx
          : null;
      final sale = await db.firstRow(
        '''
        SELECT t.valueMinor,t.categoryID,original.one_off,original.subscription,
          (SELECT COALESCE(SUM(t2.valueMinor),0) FROM sf_ledger l JOIN transactions t2 ON t2.id=l.tx WHERE l.refund_of=t.id AND l.tx IS NOT ?) AS returned
        FROM transactions t JOIN accounts a ON t.accountID=a.id
        LEFT JOIN sf_ledger original ON original.tx=t.id
        WHERE t.id=? AND t.type='E' AND t.valueMinor<0 AND t.valueScale=100 AND a.currencyId='RUB' AND (t.status IS NULL OR t.status NOT IN ('P','V'))
      ''',
        [matchingCredit, d.refundOf],
      );
      if (sale == null ||
          d.totalMinor + sale.read<int>('returned') >
              -sale.read<int>('valueMinor')) {
        throw const FormatException('refund_excess');
      }
      d = d.copyWith(
        categoryId: d.items.isEmpty
            ? sale.readNullable<String>('categoryID')
            : d.categoryId,
        oneOff: sale.data['one_off'] == 1,
        subscription: sale.data['subscription'] == 1,
      );
    }

    if (action == ImportAction.automatic && check.type == MatchType.possible) {
      return review(check.reason!, check.tx);
    }
    if (action == ImportAction.link ||
        (check.type == MatchType.attach && action != ImportAction.separate)) {
      final target = linkTo ?? check.tx!;
      if (payments.length != 1) return review('split', target);
      final canLink = await db.firstRow(
        '''
        SELECT t.id,l.receipt_id,r.fn,r.fd,r.fp,COALESCE(r.inn,l.inn) AS inn FROM transactions t
        LEFT JOIN sf_ledger l ON l.tx=t.id
        LEFT JOIN sf_receipts r ON r.id=l.receipt_id
        JOIN accounts a ON a.id=t.accountID
        WHERE t.id=? AND a.currencyId='RUB' AND t.valueMinor=? AND t.type=? AND t.valueScale=100
          AND t.intervalPeriod IS NULL AND (t.status IS NULL OR t.status NOT IN ('V','P'))
      ''',
        [target, d.signedMinor, Deduplication.dbKind(d.kind)],
      );
      if (canLink != null && Deduplication.conflictingFields(d, canLink)) {
        return review('conflicting_ids', target);
      }
      if (canLink == null) {
        throw const FormatException('link');
      }
      await _enrich(target, d, batch, confirmed);
      if (d.refundOf != null) {
        // A bank credit may have been imported before the owner chose the
        // original payment. Merge identities without posting a second return.
        await db.writeSql(
          db.sfLedger,
          '''
          INSERT INTO sf_ledger(tx,source,merchant,kind)
          SELECT id,'manual',COALESCE(title,?),'refund' FROM transactions WHERE id=?
          ON CONFLICT(tx) DO NOTHING
          ''',
          [d.merchant, target],
        );
        await RefundLinks(db).connectExisting(target, d.refundOf!);
      }
      await _claim(d, account, target, batch);
      await _history(
        d,
        batch,
        'imported',
        tx: target,
        reason: 'linked',
        reviewId: reviewId,
      );
      return (state: ImportState.linked, tx: target, reason: 'linked');
    }

    final targets = <String?>[];
    for (final p in payments) {
      if (payments.length > 1 && action == ImportAction.automatic) {
        final one = await dedup.check(
          d.copyWith(totalMinor: p.amountMinor, accountId: p.accountId),
          p.accountId,
          partial: true,
        );
        if (one.type == MatchType.possible) return review('split', one.tx);
        targets.add(one.type == MatchType.attach ? one.tx : null);
      } else {
        targets.add(null);
      }
    }
    final receiptId = d.hasReceipt
        ? await _addReceipt(d, batch, confirmed)
        : null;
    final ids = <String>[];
    for (final (i, p) in payments.indexed) {
      if (targets[i] != null) {
        final target = targets[i]!;
        await db.writeSql(
          db.sfLedger,
          'UPDATE sf_ledger SET receipt_id=?,inn=COALESCE(inn,?) WHERE tx=?',
          [receiptId, d.inn, target],
        );
        ids.add(target);
      } else {
        ids.add(await _addPayment(d, p, batch, receiptId));
      }
    }
    await _claim(d, account, ids.first, batch);
    await _history(d, batch, 'imported', tx: ids.first, reviewId: reviewId);
    return (state: ImportState.imported, tx: ids.first, reason: null);
  }

  Future<String> _addPayment(
    FinanceDraft d,
    Payment p,
    String batch,
    String? receiptId,
  ) async {
    final tx = newId();
    final transfer = d.kind == FlowKind.transfer;
    await db.writeSql(
      db.transactions,
      '''
      INSERT INTO transactions(id,date,accountID,valueMinor,valueScale,title,notes,type,categoryID,receivingAccountID,valueInDestinyMinor,valueInDestinyScale)
      VALUES(?,?,?,?,100,?,?,?,?,?,?,100)
    ''',
      [
        tx,
        d.date,
        p.accountId,
        d.kind == FlowKind.expense ? -p.amountMinor : p.amountMinor,
        d.merchant.trim(),
        d.notes,
        Deduplication.dbKind(d.kind),
        transfer ? null : d.categoryId,
        transfer ? d.destinationId : null,
        transfer ? p.amountMinor : null,
      ],
    );
    await db.writeSql(
      db.sfLedger,
      '''
      INSERT INTO sf_ledger(tx,receipt_id,source,merchant,inn,kind,one_off,subscription,refund_of,batch_id)
      VALUES(?,?,?,?,?,?,?,?,?,?)
    ''',
      [
        tx,
        receiptId,
        d.source.name,
        d.merchant.trim(),
        d.inn,
        d.kind.name,
        d.oneOff,
        d.subscription,
        d.refundOf,
        batch,
      ],
    );
    return tx;
  }

  Future<String> _addReceipt(
    FinanceDraft d,
    String batch,
    bool verified,
  ) async {
    final id = newId();
    await db.writeSql(
      db.sfReceipts,
      '''
      INSERT INTO sf_receipts(id,merchant,purchased,inn,total_minor,discount_minor,payment,fn,fd,fp,source,currency,refund,original_id,batch_id,verified)
      VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,(SELECT receipt_id FROM sf_ledger WHERE tx=?),?,?)
    ''',
      [
        id,
        d.merchant,
        d.date.toIso8601String(),
        d.inn,
        d.totalMinor,
        d.discountMinor,
        d.paymentMethod,
        d.fn,
        d.fd,
        d.fp,
        d.source.name,
        d.currency,
        d.kind == FlowKind.refund,
        d.refundOf,
        batch,
        verified,
      ],
    );
    await _items(id, d);
    return id;
  }

  Future<void> _items(String receiptId, FinanceDraft d) async {
    if (d.items.isEmpty) return;
    final actual = MinorUnits.allocate(
      d.totalMinor,
      d.items.map((item) => item.totalMinor).toList(),
    );
    for (final (i, item) in d.items.indexed) {
      await db.writeSql(
        db.sfItems,
        '''
        INSERT INTO sf_items(id,receipt_id,name,normalized,qty_micros,unit,unit_minor,total_minor,discount_minor,allocated_minor,category_id)
        VALUES(?,?,?,?,?,?,?,?,?,?,?)
      ''',
        [
          newId(),
          receiptId,
          item.name,
          item.normalized,
          item.quantityMicros,
          item.unit,
          item.priceMinor,
          item.totalMinor,
          item.discountMinor,
          actual[i],
          item.categoryId ?? d.categoryId,
        ],
      );
    }
  }

  Future<bool> _enrich(
    String tx,
    FinanceDraft d,
    String batch,
    bool confirmed, {
    bool onlyMatching = false,
  }) async {
    if (!d.hasReceipt) return false;
    final row = await db.firstRow(
      '''
      SELECT l.receipt_id,l.refund_of,r.total_minor,r.fn,r.fd,r.fp,COALESCE(r.inn,l.inn) AS inn,
        EXISTS(SELECT 1 FROM sf_items i WHERE i.receipt_id=l.receipt_id) AS detailed
      FROM transactions t LEFT JOIN sf_ledger l ON l.tx=t.id
      LEFT JOIN sf_receipts r ON r.id=l.receipt_id WHERE t.id=?
    ''',
      [tx],
    );
    if (row == null || Deduplication.conflictingFields(d, row)) {
      throw const FormatException('link');
    }
    final receiptId = row.readNullable<String>('receipt_id');
    if (receiptId == null) {
      final fresh = await _addReceipt(
        d.copyWith(
          refundOf: d.refundOf ?? row.readNullable<String>('refund_of'),
        ),
        batch,
        confirmed,
      );
      await db.writeSql(
        db.sfLedger,
        '''
        INSERT INTO sf_ledger(tx,receipt_id,source,merchant,inn,kind) VALUES(?,?,?,?,?,?)
        ON CONFLICT(tx) DO UPDATE SET receipt_id=excluded.receipt_id,inn=COALESCE(sf_ledger.inn,excluded.inn)
      ''',
        [tx, fresh, 'manual', d.merchant, d.inn, d.kind.name],
      );
      if (d.kind == FlowKind.expense) {
        await db.writeSql(
          db.sfReceipts,
          '''
          UPDATE sf_receipts SET original_id=? WHERE refund=1 AND id IN (
          SELECT receipt_id FROM sf_ledger WHERE refund_of=? AND receipt_id IS NOT NULL)
        ''',
          [fresh, tx],
        );
      }
      return true;
    }
    if (row.data['total_minor'] != d.totalMinor ||
        (onlyMatching && !d.fiscal)) {
      return false;
    }
    final newItems = row.data['detailed'] == 0 && d.items.isNotEmpty;
    final newId =
        d.fiscal && ['fn', 'fd', 'fp'].any((field) => row.data[field] == null);
    if (newItems || newId) {
      await db.writeSql(
        db.sfReceipts,
        '''
        UPDATE sf_receipts SET merchant=?,inn=COALESCE(inn,?),fn=COALESCE(fn,?),fd=COALESCE(fd,?),
          fp=COALESCE(fp,?), payment=COALESCE(payment,?),discount_minor=MAX(discount_minor,?) WHERE id=?
      ''',
        [
          d.merchant,
          d.inn,
          d.fn,
          d.fd,
          d.fp,
          d.paymentMethod,
          d.discountMinor,
          receiptId,
        ],
      );
      if (newItems) await _items(receiptId, d);
    }
    return newItems || newId;
  }

  Future<void> _claim(
    FinanceDraft d,
    String account,
    String tx,
    String batch,
  ) async {
    for (final key in d.claims(account)) {
      await db.writeSql(
        db.sfClaims,
        'INSERT INTO sf_claims(fingerprint,tx,batch_id) VALUES(?,?,?) ON CONFLICT(fingerprint) DO NOTHING',
        [key, tx, batch],
      );
      final owner = await db.firstRow(
        'SELECT tx FROM sf_claims WHERE fingerprint=?',
        [key],
      );
      if (owner?.data['tx'] != tx) {
        throw const FormatException('conflicting_ids');
      }
    }
  }

  Future<void> _history(
    FinanceDraft d,
    String batch,
    String state, {
    String? tx,
    String? candidate,
    String? reason,
    String? reviewId,
  }) async {
    final id = reviewId ?? newId();
    if (reviewId != null) {
      await db.writeSql(
        db.sfImports,
        "DELETE FROM sf_imports WHERE id=? AND state IN ('review','failed')",
        [id],
      );
    }
    final payload = state == 'review'
        ? jsonEncode(d)
        : d.source == DraftSource.bank &&
              tx != null &&
              state == 'imported' &&
              reason == null
        ? await _checksum(tx)
        : null;
    await db.writeSql(
      db.sfImports,
      '''
      INSERT INTO sf_imports(id,source,account_key,message_id,created,subject,reason,state,payload,tx,candidate,batch_id)
      VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(account_key,message_id) WHERE account_key IS NOT NULL AND message_id IS NOT NULL
      DO UPDATE SET created=excluded.created,subject=excluded.subject,reason=excluded.reason,state=excluded.state,
         payload=excluded.payload,tx=excluded.tx,candidate=excluded.candidate,batch_id=excluded.batch_id WHERE sf_imports.state IN ('failed','undone')
    ''',
      [
        id,
        d.source.name,
        d.gmailAccount,
        d.messageId,
        utcNow(),
        d.merchant,
        reason,
        state,
        payload,
        tx,
        candidate,
        batch,
      ],
    );
  }

  Future<void> recordProblem({
    required DraftSource source,
    required String subject,
    required String reason,
    String? accountKey,
    String? messageId,
    bool retryable = false,
  }) async {
    final safe = subject
        .replaceAll(RegExp(r'https?://\S+', caseSensitive: false), '…')
        .replaceAll(RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'), ' ')
        .trim();
    await db.writeSql(
      db.sfImports,
      '''
      INSERT INTO sf_imports(id,source,account_key,message_id,created,subject,reason,state)
      VALUES(?,?,?,?,?,?,?,?)
      ON CONFLICT(account_key,message_id) WHERE account_key IS NOT NULL AND message_id IS NOT NULL
      DO UPDATE SET state=excluded.state,reason=excluded.reason,created=excluded.created WHERE sf_imports.state='failed'
    ''',
      [
        newId(),
        source.name,
        accountKey,
        messageId,
        utcNow(),
        safe.length > 200 ? safe.substring(0, 200) : safe,
        reason,
        retryable ? 'failed' : 'review',
      ],
    );
  }

  Future<void> dismiss(String id) async {
    await db.writeSql(
      db.sfImports,
      "UPDATE sf_imports SET state='ignored',payload=NULL WHERE id=? AND state IN ('review','failed')",
      [id],
    );
  }

  Future<void> setItemCategory(String id, String categoryId) =>
      db.transaction(() async {
        final row = await db.firstRow(
          'SELECT normalized,category_id FROM sf_items WHERE id=?',
          [id],
        );
        if (row == null) throw const FormatException('missing_item');
        if (!(await CategoryMatcher.load(db))
            .allowed(categoryId, FlowKind.expense)) {
          throw const FormatException('category');
        }
        await CategoryMatcher.remember(
          db,
          'item',
          row.read<String>('normalized'),
          row.readNullable<String>('category_id'),
          categoryId,
        );
        await db.writeSql(
          db.sfItems,
          'UPDATE sf_items SET category_id=? WHERE id=?',
          [categoryId, id],
        );
      });

  Future<void> categorize(String tx, String categoryId) => db.transaction(
    () async {
      final row = await db.firstRow(
        "SELECT title,categoryID,type FROM transactions WHERE id=? AND type IN ('E','I')",
        [tx],
      );
      if (row == null) throw const FormatException('missing_tx');
      final kind = row.data['type'] == 'I' ? FlowKind.income : FlowKind.expense;
      if (!(await CategoryMatcher.load(db)).allowed(categoryId, kind)) {
        throw const FormatException('category');
      }
      await CategoryMatcher.remember(
        db,
        'merchant',
        row.readNullable<String>('title') ?? '',
        row.readNullable<String>('categoryID'),
        categoryId,
      );
      await db.writeSql(
        db.transactions,
        'UPDATE transactions SET categoryID=? WHERE id=?',
        [categoryId, tx],
      );
    },
  );

  Future<String> _checksum(String tx) async {
    final row = await db.firstRow(
      'SELECT t.*,l.one_off,l.subscription,l.receipt_id AS link FROM transactions t JOIN sf_ledger l ON t.id=l.tx WHERE t.id=?',
      [tx],
    );
    if (row == null) throw const FormatException('missing_tx');
    return digestBytes(utf8.encode(jsonEncode(row.data)));
  }

  /// Refuse to undo a statement if that would destroy a later edit, linked
  /// document, allocation, tag or refund. No partial undo is committed.
  Future<int> undoStatement(String id) => db.transaction(() async {
    final n = await db.writeSql(
      db.sfBatches,
      "UPDATE sf_batches SET undone=1 WHERE id=? AND source='bank' AND undone=0",
      [id],
    );
    if (n != 1) throw const FormatException('batch');
    final entries = await db.rows(
      '''
      SELECT l.tx,i.payload,
        l.refund_of IS NOT NULL OR
        EXISTS(SELECT 1 FROM sf_ledger x WHERE x.refund_of=l.tx) OR
        EXISTS(SELECT 1 FROM transactionTags x WHERE x.transactionID=l.tx) OR
        EXISTS(SELECT 1 FROM sf_claims x WHERE x.tx=l.tx AND x.batch_id!=?) AS changed
      FROM sf_ledger l LEFT JOIN sf_imports i ON i.tx=l.tx AND l.batch_id=i.batch_id AND i.state='imported'
      WHERE l.batch_id=?
    ''',
      [id, id],
    );
    for (final row in entries) {
      final tx = row.read<String>('tx');
      if (row.data['changed'] == 1 ||
          row.data['payload'] != await _checksum(tx)) {
        throw const FormatException('batch_changed');
      }
    }
    await db.writeSql(db.sfClaims, 'DELETE FROM sf_claims WHERE batch_id=?', [
      id,
    ]);
    await db.writeSql(
      db.sfImports,
      "UPDATE sf_imports SET state='undone',payload=NULL WHERE batch_id=?",
      [id],
    );
    await db.writeSql(
      db.transactions,
      'DELETE FROM transactions WHERE id IN (SELECT tx FROM sf_ledger WHERE batch_id=?)',
      [id],
    );
    await db.writeSql(
      db.sfReceipts,
      'DELETE FROM sf_receipts WHERE batch_id=? AND NOT EXISTS(SELECT 1 FROM sf_ledger WHERE receipt_id=sf_receipts.id)',
      [id],
    );
    db.markTablesUpdated({db.sfItems, db.sfLedger});
    return entries.length;
  });

  Future<void> removePayment(String tx) => db.transaction(() async {
    if (await db.firstRow('SELECT 1 FROM sf_ledger WHERE refund_of=? LIMIT 1', [
          tx,
        ]) !=
        null) {
      throw const FormatException('has_refunds');
    }
    final link = await db.firstRow(
      'SELECT receipt_id FROM sf_ledger WHERE tx=?',
      [tx],
    );
    final receipt = link?.data['receipt_id'];
    if (receipt != null) {
      final linked = await db.rows(
        'SELECT tx FROM sf_ledger WHERE receipt_id=?',
        [receipt],
      );
      if (linked.length > 1) throw const FormatException('split');
    }
    await db.writeSql(db.transactions, 'DELETE FROM transactions WHERE id=?', [
      tx,
    ]);
    if (receipt != null) {
      await db.writeSql(db.sfReceipts, 'DELETE FROM sf_receipts WHERE id=?', [
        receipt,
      ]);
    }
    db.markTablesUpdated({
      db.accounts,
      db.sfItems,
      db.sfLedger,
      db.sfImports,
      db.sfClaims,
    });
  });
  Future<FinanceDraft> draftFor(String tx) async {
    final r = await db.firstRow(
      '''
      SELECT t.*,l.receipt_id,l.source AS channel,l.merchant,l.inn,
        COALESCE(original.one_off,l.one_off) AS one_off,
        COALESCE(original.subscription,l.subscription) AS subscription,l.refund_of
      FROM transactions t LEFT JOIN sf_ledger l ON l.tx=t.id
      LEFT JOIN sf_ledger original ON original.tx=l.refund_of
      WHERE t.id=? AND t.type IN ('E','I','T') AND t.valueScale=100 AND t.intervalPeriod IS NULL
    ''',
      [tx],
    );
    if (r == null) throw const FormatException('missing_tx');
    final amount = r.read<int>('valueMinor');
    final kind = switch (r.data['type']) {
      'I' => FlowKind.income,
      'T' => FlowKind.transfer,
      _ => amount < 0 ? FlowKind.expense : FlowKind.refund,
    };
    final receiptId = r.readNullable<String>('receipt_id');
    final receipt = receiptId == null
        ? null
        : await db.firstRow('SELECT * FROM sf_receipts WHERE id=?', [
            receiptId,
          ]);
    final lines = receiptId == null
        ? const <LineItem>[]
        : [
            for (final v in await db.rows(
              'SELECT * FROM sf_items WHERE receipt_id=? ORDER BY rowid',
              [receiptId],
            ))
              LineItem(
                name: v.read('name'),
                normalizedName: v.read('normalized'),
                totalMinor: v.read('total_minor'),
                categoryId: v.readNullable('category_id'),
                quantityMicros: v.readNullable('qty_micros'),
                unit: v.readNullable('unit'),
                priceMinor: v.readNullable('unit_minor'),
                discountMinor: v.read('discount_minor'),
              ),
          ];
    final payments = receiptId == null
        ? const <Payment>[]
        : [
            for (final p in await db.rows(
              'SELECT t.accountID,t.valueMinor FROM sf_ledger l JOIN transactions t ON t.id=l.tx WHERE l.receipt_id=? ORDER BY t.rowid',
              [receiptId],
            ))
              Payment(p.read('accountID'), p.read<int>('valueMinor').abs()),
          ];
    return FinanceDraft(
      merchant:
          (receipt?.data['merchant'] ??
                  r.data['title'] ??
                  r.data['merchant'] ??
                  '')
              as String,
      date: r.read<DateTime>('date').toLocal(),
      totalMinor: receipt?.read<int>('total_minor') ?? amount.abs(),
      kind: kind,
      source:
          DraftSource.values
              .where((s) => s.name == r.data['channel'])
              .firstOrNull ??
          DraftSource.manual,
      accountId: r.read('accountID'),
      destinationId: r.readNullable('receivingAccountID'),
      categoryId: r.readNullable('categoryID'),
      notes: r.readNullable('notes'),
      oneOff: r.data['one_off'] == 1,
      subscription: r.data['subscription'] == 1,
      refundOf: r.readNullable('refund_of'),
      receipt: receipt != null,
      items: lines,
      payments: payments.length < 2 ? [] : payments,
      fn: receipt?.readNullable('fn'),
      fd: receipt?.readNullable('fd'),
      fp: receipt?.readNullable('fp'),
      inn:
          receipt?.readNullable<String>('inn') ?? r.readNullable<String>('inn'),
      paymentMethod: receipt?.readNullable('payment'),
      discountMinor: receipt?.read<int>('discount_minor') ?? 0,
    );
  }

  /// In-place update to preserve foreign keys, labels and strong claims.
  /// A corrected document is never allowed to silently rewrite a bank split.
  Future<void> updatePayment(
    String tx,
    FinanceDraft value, {
    FinanceDraft? expected,
  }) => db.transaction(() async {
    final before = await draftFor(tx);
    if (expected != null && jsonEncode(before) != jsonEncode(expected)) {
      throw const FormatException('changed');
    }
    if (before.payments.isNotEmpty || value.payments.isNotEmpty) {
      throw const FormatException('split');
    }
    final d = (await CategoryMatcher.load(db)).classify(value);
    d.validate(confirmed: true);
    if (d.hasReceipt != before.hasReceipt ||
        d.kind != before.kind ||
        d.refundOf != before.refundOf ||
        d.inn != before.inn ||
        d.fn != before.fn ||
        d.fd != before.fd ||
        d.fp != before.fp ||
        ((before.fiscal ||
                before.source == DraftSource.bank ||
                before.refundOf != null) &&
            d.totalMinor != before.totalMinor)) {
      throw const FormatException('linked');
    }
    if ((before.accountId != d.accountId ||
            d.totalMinor != before.totalMinor) &&
        (before.source == DraftSource.bank || await db.hasBankClaim(tx))) {
      // Bank IDs are scoped to this account and must not silently change owner.
      throw const FormatException('linked');
    }
    if (d.totalMinor != before.totalMinor) {
      final returns = await db.firstRow(
        'SELECT 1 FROM sf_ledger WHERE refund_of=? LIMIT 1',
        [tx],
      );
      if (returns != null) throw const FormatException('linked');
    }
    final account = d.accountId ?? before.accountId!;
    await _validateAccount(
      account,
      d.date,
      transfer: d.kind == FlowKind.transfer,
    );
    if (d.kind == FlowKind.transfer) {
      await _validateAccount(d.destinationId!, d.date, transfer: true);
    }
    await db.writeSql(
      db.transactions,
      '''
      UPDATE transactions SET date=?,accountID=?,valueMinor=?,title=?,notes=?,categoryID=?,
      receivingAccountID=?,valueInDestinyMinor=? WHERE id=?
    ''',
      [
        d.date,
        account,
        d.signedMinor,
        d.merchant,
        d.notes,
        d.categoryId,
        d.kind == FlowKind.transfer ? d.destinationId : null,
        d.kind == FlowKind.transfer ? d.totalMinor : null,
        tx,
      ],
    );
    await db.writeSql(
      db.sfLedger,
      '''
      INSERT INTO sf_ledger(tx,source,merchant,kind,one_off,subscription) VALUES(?,?,?,?,?,?)
      ON CONFLICT(tx) DO UPDATE SET merchant=excluded.merchant,one_off=excluded.one_off,subscription=excluded.subscription
    ''',
      [
        tx,
        before.source.name,
        d.merchant,
        d.kind.name,
        d.oneOff,
        d.subscription,
      ],
    );
    if (d.categoryId != null) {
      await CategoryMatcher.remember(
        db,
        'merchant',
        d.merchant,
        before.categoryId,
        d.categoryId!,
      );
    }
    if (before.hasReceipt) {
      final id = (await db.firstRow(
        'SELECT receipt_id FROM sf_ledger WHERE tx=?',
        [tx],
      ))!.read<String>('receipt_id');
      await db.writeSql(
        db.sfReceipts,
        '''
        UPDATE sf_receipts SET merchant=?,purchased=?,total_minor=?,discount_minor=?,payment=?,verified=1 WHERE id=?
      ''',
        [
          d.merchant,
          d.date.toIso8601String(),
          d.totalMinor,
          d.discountMinor,
          d.paymentMethod,
          id,
        ],
      );
      for (final line in d.items) {
        final old = before.items
            .where((item) => item.normalized == line.normalized)
            .firstOrNull;
        if (old != null && line.categoryId != null) {
          await CategoryMatcher.remember(
            db,
            'item',
            line.name,
            old.categoryId,
            line.categoryId!,
          );
        }
      }
      if (jsonEncode(before.items) != jsonEncode(d.items) ||
          before.totalMinor != d.totalMinor) {
        await db.writeSql(
          db.sfItems,
          'DELETE FROM sf_items WHERE receipt_id=?',
          [id],
        );
        await _items(id, d);
      }
    }
  });

  Future<void> removeReceipt(String id) => db.transaction(() async {
    if (await db.firstRow(
          'SELECT 1 FROM sf_ledger sale JOIN sf_ledger credit ON credit.refund_of=sale.tx WHERE sale.receipt_id=? LIMIT 1',
          [id],
        ) !=
        null) {
      throw const FormatException('has_refunds');
    }
    await db.writeSql(
      db.transactions,
      'DELETE FROM transactions WHERE id IN (SELECT tx FROM sf_ledger WHERE receipt_id=?)',
      [id],
    );
    await db.writeSql(db.sfReceipts, 'DELETE FROM sf_receipts WHERE id=?', [
      id,
    ]);
    db.markTablesUpdated({
      db.accounts,
      db.sfLedger,
      db.sfItems,
      db.sfClaims,
      db.sfImports,
    });
  });
}
