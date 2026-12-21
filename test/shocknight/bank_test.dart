import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/bank_reader.dart';
import 'package:monekin/core/services/shocknight/documents.dart';

import 'database_fixture.dart';

const statement = '''"Дата операции";"Дата платежа";"Номер карты";"Статус";"Сумма операции";"Валюта операции";"Сумма платежа";"Валюта платежа";"Кэшбэк";"Категория";"MCC";"Описание";"Номер операции"
"11.12.2025 20:01:04";"12.12.2025";"*1245";"OK";"-151,55";"RUB";"-151,55";"RUB";"";"Супермаркеты";"5411";"Лента";"A101"
"12.12.2025 11:10:50";"12.12.2025";"*7777";"OK";"+101,50";"RUB";"+101,50";"RUB";"";"Возврат";"5411";"Лента";"A102"
"12.12.2025 11:14:00";"";"*1245";"FAILED";"12";"RUB";"12";"RUB";"";"";"";"Зачисление";"A103"
"12.12.2025 11:14:00";"";"*1245";"OK";"-10.00";"EUR";"-990,91";"RUB";"";"";"";"Оплата; заказ";"A104"
"13.12.2025 11:14:00";"";"*1245";"OK";"-99.00";"EUR";"-99";"EUR";"";"";"";"Оплата";"A105"
"14.12.2025 11:14:00";"";"*1245";"OK";"-9500,00";"RUB";"-9500";"RUB";"";"Переводы";"";"Перевод между своими счетами";"A106"
"16.12.2025 11:14:00";"";"*1245";"OK";"45000,00";"RUB";"45000";"RUB";"";"";"";"Зарплата";"A107"
''';

void main() {
  StatementTable read(String text) =>
      BankReader.parse(DocumentInput.text(text)).single;
  test('T-Bank chooses the settlement amount, skips pending and other currencies, resolves cards', () {
    final table = read(statement);
    expect(table.tbank, true);
    final data = table.read(account: 'sf-card', cards: {'7777': 'sf-cash'});
    expect(data.drafts.map((d) => d.totalMinor), [
      15155,
      10150,
      99091,
      950000,
      4500000,
    ]);
    expect(data.drafts.map((d) => d.kind), [
      FlowKind.expense,
      FlowKind.refund,
      FlowKind.expense,
      FlowKind.transfer,
      FlowKind.income,
    ]);
    expect(data.drafts[1].accountId, 'sf-cash');
    expect(data.drafts[2].merchant, 'Оплата; заказ');
    expect(data.drafts[3].destinationId, isNull);
    expect(data.skipped, {4: SkipReason.status, 6: SkipReason.foreign});
    expect(data.drafts[0].date, DateTime(2025, 12, 11, 20, 1, 4));
    expect(data.drafts[0].bankId, 'A101');
    expect(
      data.drafts.map((d) => d.fileHash).toSet().length,
      data.drafts.length,
    );
  });
  test('universal CSV, header selection, separate debit/credit and exact minor units', () {
    final table = read(
      'Счёт в банке\nДата,Получатель,Дебет,Кредит\n25.07.2026,Яндекс,"1 500,04",\n26.07.2026,Выплата,,100.11\n30.02.2026,Ошибка,,1.22\n12.04.2026,Двойная,1,2',
    );
    final result = table.read(account: 'sf-card');
    expect(table.headerIndex, 1);
    expect(result.drafts.map((e) => e.signedMinor), [-150004, 10011]);
    expect(result.skipped.values, [
      SkipReason.invalidDate,
      SkipReason.conflict,
    ]);
    final manual = read('a|b|c\nТо, что нужно|100.01|2025-03-19');
    expect(
      manual
          .read(
            account: 'wallet',
            invertSign: true,
            columns: {
              BankColumn.date: 2,
              BankColumn.description: 0,
              BankColumn.amount: 1,
            },
          )
          .drafts
          .single
          .signedMinor,
      -10001,
    );
    expect(() => manual.read(account: 'wallet'), throwsFormatException);
    expect(statementAmount('-1,234.56'), -123456);
    expect(statementAmount('(1.234,56 ₽)'), -123456);
    expect(() => statementAmount('1.555'), throwsFormatException);
  });
  test('JSON flat rows only, duplicate input, field direction handling', () {
    final data = read(
      jsonEncode({
        'transactions': [
          {
            'date': '2024-02-29',
            'amountMinor': 877,
            'merchant': 'АЗС',
            'type': 'expense',
            'transactionId': '123',
          },
          {
            'date': 1709251234,
            'amountMinor': 300000,
            'merchant': 'СБП',
            'type': 'credit',
          },
          {'date': '2024-03-01', 'amountMinor': 0, 'merchant': 'Ноль'},
        ],
      }),
    ).read(account: 'sf-card');
    expect(data.drafts.map((d) => d.signedMinor), [-877, 300000]);
    expect(data.drafts[0].bankId, '123');
    expect(data.drafts[1].needsReview, true);
    expect(data.skipped.values.single, SkipReason.invalidAmount);
    expect(
      () => read('{"transactions":[{"date":"2026-03-10","items":[1]}]}'),
      throwsFormatException,
    );
    expect(
      () => read('{"format":"shocknight.import","operations":[{}]}'),
      throwsFormatException,
    );
  });
  test('read an independent spreadsheet and convert Excel date serials', () {
    final source = DocumentInput(
      File('test/shocknight/synthetic.xlsx').readAsBytesSync(),
    );
    final data = BankReader.parse(source).single.read(account: 'sf-card');
    expect(data.drafts.map((d) => d.totalMinor), [10051, 29240]);
    expect(data.drafts.first.date, DateTime(2025, 12, 8, 7, 30));
    expect(data.skipped.values.single, SkipReason.status);
  });
  test(
    'PDF rows are drafts, no guess for two different amounts or a missing sign',
    () {
      const body = '''Выписка по счёту
09.12.2026 10:35
09.12.2026 10:37
−1 594,12 ₽ -330,02 ₽ Оплата товара
10.12.2026 11:00 -1 000,40 ₽ Пятёрочка 1234
11.12.2026
12:00
+80 012,00 ₽
Зарплата 1234
11.12.2026 12:00 500,00 ₽ Списание
''';
      final source = DocumentInput(Uint8List.fromList(utf8.encode('%PDF-1.6')));
      final table = BankReader.parse(source, pdfText: body).single;
      final result = table.read(account: 'sf-card');
      expect(table.unreadable, 2);
      expect(result.drafts.map((d) => d.signedMinor), [-100040, 8001200]);
      expect(result.drafts.first.merchant, 'Пятёрочка');
      expect(result.drafts.every((d) => d.needsReview), true);
    },
  );
  test('confirmed CSV can be undone and re-imported, links one check and blocks exact repeats', () async {
    final db = await financeFixture();
    addTearDown(db.close);
    final ledger = LedgerService(db);
    final batch = read(statement)
        .read(account: 'sf-card')
        .drafts
        .where((e) => e.kind != FlowKind.transfer)
        .toList();
    final saved = await ledger.saveBatch(batch, confirmed: true);
    expect(
      saved.entries.map((e) => e.state),
      everyElement(ImportState.imported),
    );
    expect(await ledger.undoStatement(saved.id), batch.length);
    expect(await db.select(db.transactions).get(), isEmpty);
    await ledger.saveBatch(batch, confirmed: true);
    final replay = await ledger.saveBatch(batch, confirmed: true);
    expect(
      replay.entries.map((e) => e.state),
      everyElement(ImportState.duplicate),
    );
    final l = await ledger.save(
      FinanceDraft(
        merchant: 'Лента',
        totalMinor: 15155,
        source: DraftSource.gmail,
        gmailAccount: 'family',
        messageId: '004',
        receipt: true,
        date: batch.first.date,
        items: const [LineItem(name: 'Кофе', totalMinor: 15155)],
      ),
      confirmed: true,
    );
    expect(l.state, ImportState.linked);
    expect(await db.select(db.transactions).get(), hasLength(batch.length));
    expect(await db.select(db.sfItems).get(), hasLength(1));
  });
}
