import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/category_matcher.dart';
import 'package:monekin/core/database/services/shocknight/deduplication.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/queries.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'database_fixture.dart';

void main() {
  late AppDB db;
  late LedgerService ledger;
  final time = DateTime(2026, 1, 21, 17, 30);
  final purchase = FinanceDraft(
    merchant: 'Лента',
    totalMinor: 250000,
    date: time,
    accountId: 'sf-card',
    source: DraftSource.manual,
  );
  final receipt = purchase.copyWith(
    source: DraftSource.gmail,
    gmailAccount: 'first',
    messageId: '1234',
    receipt: true,
    inn: '1234567890',
    fn: '123456789',
    fd: '14',
    fp: '732',
    items: const [
      LineItem(name: 'Креветки королевские', totalMinor: 200000),
      LineItem(name: 'Порошок стиральный', totalMinor: 50000),
    ],
  );
  final bank = purchase.copyWith(
    source: DraftSource.bank,
    merchant: 'LENTA 003 MOSKVA',
    bankId: 'payment',
  );
  Future<int> count(String table) async =>
      (await db.firstRow('SELECT count(*) AS n FROM $table'))!.read<int>('n');
  setUp(() async {
    db = await financeFixture();
    ledger = LedgerService(db);
  });
  tearDown(() async {
    expect(await db.rows('PRAGMA foreign_key_check'), isEmpty);
    await db.close();
  });
  test('starting accounts do not invent operations or balances', () async {
    expect((await db.select(db.accounts).get()).map((a) => a.iniValueMinor), [
      0,
      0,
    ]);
    expect(await count('transactions'), 0);
    expect(await ledger.defaultAccount(), 'sf-card');
  });
  test('mixed basket is one expense with independent categories', () async {
    expect((await ledger.save(receipt)).state, ImportState.imported);
    final items = await db.select(db.sfItems).get();
    expect(items.map((e) => e.categoryId), ['2_4', '6_6']);
    expect(items.map((e) => e.allocatedMinor), [200000, 50000]);
    expect((await db.select(db.transactions).getSingle()).valueMinor, -250000);
  });
  test(
    'invoice adjustment allocated exactly, anomaly needs manual review',
    () async {
      final adjusted = receipt.copyWith(totalMinor: 249997, discountMinor: 3);
      await ledger.save(adjusted);
      expect((await db.select(db.sfItems).get()).map((e) => e.allocatedMinor), [
        199998,
        49999,
      ]);
      final wrong = receipt.copyWith(
        messageId: '2',
        fd: '345',
        totalMinor: 230000,
      );
      expect((await ledger.save(wrong)).state, ImportState.review);
      final row = (await db.rows(
        "SELECT * FROM sf_imports WHERE state='review'",
      )).single;
      expect(
        FinanceDraft.fromJson(jsonDecode(row.read('payload'))).discrepancy,
        20000,
      );
      expect(await count('transactions'), 1);
      await ledger.save(wrong, confirmed: true, reviewId: row.read('id'));
      expect(await count('transactions'), 2);
      expect(await count('sf_imports'), 2);
    },
  );
  test(
    'Fiscal numbers are compared numerically across print, QR and JSON imports',
    () async {
      final printed = receipt.copyWith(fd: '00014', fp: '000732');
      final first = await ledger.save(printed);
      final file = receipt.copyWith(
        gmailAccount: null,
        messageId: null,
        source: DraftSource.file,
      );
      final second = await ledger.save(file);
      expect(second.state, ImportState.duplicate);
      expect(second.tx, first.tx);
      expect(await count('sf_claims'), 2);
      expect(await count('transactions'), 1);
      expect((await db.select(db.sfReceipts).getSingle()).fp, '000732');
      final distinct = await ledger.save(file.copyWith(fn: '0${file.fn}'));
      expect(distinct.state, ImportState.imported);
      expect(await count('transactions'), 2);
    },
  );
  test(
    'Legacy padded receipt claims still identify their original split payment',
    () async {
      final split = receipt.copyWith(
        fd: '00014',
        fp: '000732',
        payments: const [
          Payment('sf-cash', 110000),
          Payment('sf-card', 140000),
        ],
      );
      final saved = await ledger.save(split);
      final old = fingerprint('fiscal', [split.fn!, split.fd!, split.fp!]);
      await db.customStatement(
        "UPDATE sf_claims SET fingerprint=? WHERE fingerprint LIKE 'fiscal:%'",
        [old],
      );
      final again = receipt.copyWith(
        gmailAccount: null,
        messageId: null,
        source: DraftSource.qr,
      );
      final same = await ledger.save(again);
      expect(same.state, ImportState.duplicate);
      expect(same.tx, saved.tx);
      expect((await ledger.save(again)).state, ImportState.duplicate);
      expect(await count('transactions'), 2);
      expect(await count('sf_receipts'), 1);
      expect(await count('sf_claims'), 3);
      final wrong = await ledger.save(
        again.copyWith(totalMinor: 110000, items: []),
      );
      expect(wrong.state, ImportState.review);
      expect(wrong.reason, 'different_amount');
      expect(await count('transactions'), 2);
    },
  );
  test('A split bank statement is compared to the exact leg, never the whole basket', () async {
    final saved = await ledger.save(bank.copyWith(totalMinor: 150000));
    await ledger.save(
      receipt.copyWith(
        payments: const [
          Payment('sf-card', 150000),
          Payment('sf-cash', 100000),
        ],
      ),
    );
    expect(
      (await ledger.save(bank.copyWith(totalMinor: 150000))).state,
      ImportState.duplicate,
    );
    final conflict = await ledger.save(bank);
    expect(conflict.state, ImportState.review);
    expect(conflict.tx, saved.tx);
    expect(await count('transactions'), 2);
  });
  test('Gmail ID scoped per account, file and fiscal IDs global', () async {
    final first = await ledger.save(receipt);
    final file = digestBytes([3, 5, 7]);
    expect((await ledger.save(receipt)).state, ImportState.duplicate);
    final extra = receipt.copyWith(gmailAccount: 'second', fileHash: file);
    expect((await ledger.save(extra)).tx, first.tx);
    expect(
      (await ledger.save(purchase.copyWith(fileHash: file))).state,
      ImportState.duplicate,
    );
    expect(await count('transactions'), 1);
    expect(await count('sf_imports'), 3);
    expect(await count('sf_claims'), 4);
  });
  test(
    'same totals on different fiscal documents or bank payments are distinct',
    () async {
      await ledger.save(receipt);
      expect(
        (await ledger.save(receipt.copyWith(fd: '15', messageId: '1235')))
            .state,
        ImportState.imported,
      );
      expect(await count('transactions'), 2);
      expect((await ledger.save(bank)).state, ImportState.review);
      final different = bank.copyWith(
        merchant: 'Яндекс Такси',
        totalMinor: 23145,
      );
      await ledger.save(different);
      expect(
        (await ledger.save(different.copyWith(bankId: 'xyz'))).state,
        ImportState.imported,
      );
      expect((await ledger.save(different)).state, ImportState.duplicate);
      expect(await count('transactions'), 4);
    },
  );
  test(
    'bank row receives a receipt in either order without double spending',
    () async {
      final first = await ledger.save(bank);
      final result = await ledger.save(receipt);
      expect(result.state, ImportState.linked);
      expect(result.tx, first.tx);
      expect(await count('transactions'), 1);
      expect(await count('sf_items'), 2);
      final second = receipt.copyWith(
        fd: '55',
        messageId: '9',
        date: time.add(const Duration(days: 7)),
      );
      final reverse = await ledger.save(second);
      final result2 = await ledger.save(
        bank.copyWith(date: second.date, bankId: 'other'),
      );
      expect(result2.state, ImportState.linked);
      expect(result2.tx, reverse.tx);
      expect(await count('transactions'), 2);
    },
  );
  test('voice, manual, clock uncertainty, user match and explicit different purchase', () async {
    final manual = await ledger.save(purchase);
    final fromVoice = purchase.copyWith(
      source: DraftSource.voice,
      merchant: 'Лента магазин',
      date: time.add(const Duration(hours: 2)),
    );
    final result = await ledger.save(fromVoice);
    expect(result.state, ImportState.review);
    expect(result.tx, manual.tx);
    final review = await db.firstRow(
      "SELECT id FROM sf_imports WHERE state='review'",
    );
    expect(
      (await ledger.save(
        fromVoice,
        action: ImportAction.separate,
        confirmed: true,
        reviewId: review!.read('id'),
      )).state,
      ImportState.imported,
    );
    expect(await count('transactions'), 2);
    final possible = await ledger.save(receipt);
    expect(possible.state, ImportState.review);
    expect(
      (await ledger.save(
        receipt,
        action: ImportAction.link,
        linkTo: manual.tx,
        confirmed: true,
        reviewId: (await db.firstRow(
          "SELECT id FROM sf_imports WHERE state='review'",
        ))!.read('id'),
      )).state,
      ImportState.linked,
    );
    expect(await count('sf_items'), 2);
    expect(await count('transactions'), 2);
  });
  test('Unverified matches cannot register file or message claims on existing receipts', () async {
    final existing = await ledger.save(receipt.copyWith(items: const []));
    final priorClaims = await count('sf_claims');
    final later = receipt.copyWith(
      needsReview: true,
      messageId: 'review_me',
      fileHash: 'a' * 64,
    );
    final decision = await ledger.save(later);
    expect(decision.state, ImportState.review);
    expect(decision.tx, existing.tx);
    expect(await count('sf_claims'), priorClaims);
    expect(await count('sf_items'), 0);
    final review = await db.firstRow(
      "SELECT id FROM sf_imports WHERE state='review'",
    );
    final confirmed = await ledger.save(
      later,
      confirmed: true,
      reviewId: review!.read('id'),
    );
    expect(confirmed.state, ImportState.linked);
    expect(await count('sf_claims'), priorClaims + 2);
    expect(await count('sf_items'), 2);
    expect(await count('transactions'), 1);
  });

  test(
    'An exact file match cannot join conflicting partial fiscal fields',
    () async {
      final original = receipt.copyWith(
        fn: '123456789',
        fd: null,
        fp: null,
        items: const [],
        fileHash: 'b' * 64,
      );
      final existing = await ledger.save(original);
      final conflict = await ledger.save(
        receipt.copyWith(
          messageId: 'second',
          fn: '987654321',
          fileHash: 'b' * 64,
        ),
      );
      expect(conflict.state, ImportState.review);
      expect((await db.select(db.sfReceipts).getSingle()).fd, isNull);
      expect(await count('sf_items'), 0);
      final extra = await ledger.save(
        receipt.copyWith(
          messageId: 'third',
          fileHash: 'b' * 64,
          items: const [],
        ),
      );
      expect(extra.state, ImportState.linked);
      expect(extra.tx, existing.tx);
      expect((await db.select(db.sfReceipts).getSingle()).fp, '732');
      expect(await count('transactions'), 1);
    },
  );

  test('A prior day-only movement at midnight does not silently capture an early receipt', () async {
    final midnight = DateTime(2026, 1, 21);
    final existing = await ledger.save(
      bank.copyWith(date: midnight, dateOnly: true),
    );
    final result = await ledger.save(
      receipt.copyWith(date: midnight.add(const Duration(minutes: 3))),
    );
    expect(result.state, ImportState.review);
    expect(result.tx, existing.tx);
    expect(await count('transactions'), 1);
    expect(await count('sf_items'), 0);
  });

  test(
    'A contradictory seller tax ID stays out of an existing fiscal document',
    () async {
      await ledger.save(receipt);
      final next = await ledger.save(
        receipt.copyWith(messageId: 'wrongSeller', inn: '0987654321'),
      );
      expect(next.state, ImportState.review);
      expect((await db.select(db.sfReceipts).getSingle()).inn, '1234567890');
      expect(await count('transactions'), 1);
    },
  );
  test('inconsistent strong evidence never overwrites a payment', () async {
    await ledger.save(receipt);
    final altered = receipt.copyWith(totalMinor: 120000, messageId: 'other');
    expect(
      (await ledger.save(
        altered,
        confirmed: true,
        action: ImportAction.separate,
      )).state,
      ImportState.review,
    );
    expect((await db.select(db.transactions).getSingle()).valueMinor, -250000);
  });
  test('total-only QR can be enriched with an itemized document', () async {
    final qr = receipt.copyWith(
      source: DraftSource.qr,
      gmailAccount: null,
      messageId: null,
      items: [],
    );
    await ledger.save(qr);
    expect((await ledger.save(receipt)).state, ImportState.linked);
    expect(await count('transactions'), 1);
    expect(await count('sf_items'), 2);
  });
  test('partial and full refunds are positive expense corrections, over-refund blocked', () async {
    final sold = await ledger.save(receipt);
    final refund = purchase.copyWith(
      kind: FlowKind.refund,
      refundOf: sold.tx,
      totalMinor: 100000,
    );
    await ledger.save(refund);
    await ledger.save(refund.copyWith(totalMinor: 150000));
    expect(
      (await db.rows(
        "SELECT sum(valueMinor) AS v FROM transactions WHERE type='E'",
      )).single.data['v'],
      0,
    );
    await expectLater(
      ledger.save(refund.copyWith(totalMinor: 1)),
      throwsFormatException,
    );
    expect(await count('transactions'), 3);
  });
  test('split card + cash reconcile to the same receipt and enrich a preceding bank row', () async {
    await ledger.save(bank.copyWith(totalMinor: 150000));
    final split = receipt.copyWith(
      payments: const [Payment('sf-card', 150000), Payment('sf-cash', 100000)],
    );
    await ledger.save(split);
    expect(await count('transactions'), 2);
    expect(await count('sf_receipts'), 1);
    expect(await count('sf_items'), 2);
    expect(
      (await db.select(db.sfLedger).get())
          .map((l) => l.receiptId)
          .toSet()
          .length,
      1,
    );
    expect(
      (await db.rows('SELECT sum(valueMinor) AS v FROM transactions'))
          .single
          .data['v'],
      -250000,
    );
    await expectLater(
      ledger.save(receipt.copyWith(payments: const [Payment('sf-cash', 1)])),
      throwsFormatException,
    );
  });
  test('transfers excluded and invalid batch rolled back', () async {
    final transfer = purchase.copyWith(
      kind: FlowKind.transfer,
      destinationId: 'sf-cash',
    );
    await ledger.save(transfer);
    final t = await db.select(db.transactions).getSingle();
    expect(t.categoryID, isNull);
    expect(t.valueMinor, t.valueInDestinyMinor);
    await expectLater(
      ledger.saveBatch([receipt, transfer.copyWith(destinationId: 'sf-card')]),
      throwsFormatException,
    );
    expect(await count('transactions'), 1);
    expect(await count('sf_items'), 0);
  });
  test(
    'rules outrank corrections, corrections outrank local product dictionaries',
    () async {
      await ledger.save(receipt);
      final shrimp = (await db.select(db.sfItems).get()).first;
      await ledger.setItemCategory(shrimp.id, '2_10');
      expect(
        (await CategoryMatcher.load(db))
            .classify(receipt)
            .items
            .first
            .categoryId,
        '2_10',
      );
      await CategoryMatcher.addRule(db, 'item', 'КРЕВЕТКИ', '2_2');
      expect(
        (await CategoryMatcher.load(db))
            .classify(receipt)
            .items
            .first
            .categoryId,
        '2_2',
      );
      await CategoryMatcher.addRule(
        db,
        'recipient',
        'лента',
        '19',
        priority: 150,
      );
      expect(
        (await CategoryMatcher.load(db)).classify(receipt).categoryId,
        '19',
      );
      expect(await count('sf_corrections'), 1);
    },
  );
  test(
    'bank undo is selective, atomic, replayable and protects edited entries',
    () async {
      final batch = await ledger.saveBatch([
        bank,
        bank.copyWith(totalMinor: 15500, bankId: '2'),
      ]);
      await ledger.save(purchase.copyWith(totalMinor: 2800));
      expect(await ledger.undoStatement(batch.id), 2);
      expect(await count('transactions'), 1);
      await expectLater(ledger.undoStatement(batch.id), throwsFormatException);
      final second = await ledger.saveBatch([bank]);
      await ledger.categorize(second.entries.first.tx!, '11');
      await expectLater(ledger.undoStatement(second.id), throwsFormatException);
      expect(await count('transactions'), 2);
    },
  );
  test('bank undo never deletes a later attachment', () async {
    final batch = await ledger.saveBatch([bank]);
    await ledger.save(receipt);
    await expectLater(ledger.undoStatement(batch.id), throwsFormatException);
    expect(await count('transactions'), 1);
    expect(await count('sf_receipts'), 1);
  });
  test('merchant punctuation and transliteration compare locally', () {
    expect(Deduplication.similarity('LENTA 567 MOSKVA', 'ООО «Лента»'), 1);
    expect(Deduplication.similarity('Магнит', 'Магнит Косметик'), .9);
    expect(Deduplication.similarity('', ''), 0);
  });
}
