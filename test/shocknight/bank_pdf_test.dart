import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/bank_reader.dart';
import 'package:monekin/core/services/shocknight/documents.dart';

import 'database_fixture.dart';

void main() {
  final input = DocumentInput(
    Uint8List.fromList(utf8.encode('%PDF-1.6 synthetic')),
  );
  StatementTable parse(String text) =>
      BankReader.parse(input, pdfText: text).single;
  const tbank = '''АО «ТБанк»
Выписка по счёту за март 2026 г.
Дата и время операции     Дата списания
Сумма операции       Сумма платежа       Описание       Номер карты''';
  const multiple = '''$tbank
02.03.2026 10:17:07 03.03.2026 09:00 −1 234,56 ₽ -1234.56 RUB Лента *7777
05.03.2026
19:04
06.03.2026
00:41
+1 200,01 ₽
+1 200,01 RUR
Возврат покупки «Пятёрочка»
•••• 4242
08.03.2026 08:53 +79 500,00 ₽ Зарплата 2222
09.03.2026 14:29 -540,14 ₽ Внутренний перевод 4242
''';
  test(
    'T-Bank two dates, repeated equal amounts, line breaks and card aliases',
    () {
      final table = parse(multiple);
      final data = table.read(
        account: 'sf-card',
        cards: {'7777': 'sf-cash', '4242': 'sf-cash'},
      );
      expect(table.tbank, isTrue);
      expect(table.unreadable, 0);
      expect(data.skipped, isEmpty);
      expect(data.drafts.map((d) => d.totalMinor), [
        123456,
        120001,
        7950000,
        54014,
      ]);
      expect(data.drafts.map((d) => d.kind), [
        FlowKind.expense,
        FlowKind.refund,
        FlowKind.income,
        FlowKind.transfer,
      ]);
      expect(data.drafts.map((d) => d.accountId), [
        'sf-cash',
        'sf-cash',
        'sf-card',
        'sf-cash',
      ]);
      expect(data.drafts.map((d) => d.merchant), [
        'Лента',
        'Возврат покупки «Пятёрочка»',
        'Зарплата',
        'Внутренний перевод',
      ]);
      expect(data.drafts.first.date, DateTime(2026, 3, 2, 10, 17, 7));
      expect(data.drafts[1].date, DateTime(2026, 3, 5, 19, 4));
      expect(data.drafts.every((d) => d.needsReview), isTrue);
    },
  );
  test('non-ruble currency, contradictory sums, a missing sign or excess decimals require review', () {
    final table = parse('''$tbank
03.03.2026 13:15 −450,003 ₽ Неверная точность 1111
03.03.2026 13:30 -4 200,00 KZT Кафе 1111
03.03.2026 14:03 +100,30 CNY Услуга 1111
03.03.2026 15:14 -99,99 ₽ +99,99 ₽ Два разных направления 1111
04.03.2026 19:49 -4,50 EUR -421,75 ₽ Конвертация 1111
05.03.2026 10:49 421,75 ₽ Нет знака 1111
06.03.2026 19:11 +4,00 ₽ Аптека 1111
''');
    expect(table.unreadable, 6);
    final row = table.read(account: 'sf-card').drafts.single;
    expect(row.signedMinor, 400);
    expect(row.merchant, 'Аптека');
  });
  test('a lone date cannot shift the next payment in a generic statement', () {
    final table = parse('''Выписка по счёту в рублях
04.03.2026
05.03.2026 08:30 -333,55 ₽ Такси
06.03.2026 09:15 -410,00 ₽ Магазин 8888
''');
    expect(table.unreadable, 1);
    final data = table.read(account: 'sf-card', cards: {'8888': 'sf-cash'});
    expect(data.drafts.first.date, DateTime(2026, 3, 5, 8, 30));
    expect(data.drafts.last.accountId, 'sf-card');
    expect(data.drafts.last.totalMinor, 41000);
  });
  test('structured statement skips foreign duplicates and footer balances', () {
    final table = parse('''$tbank
12.03.2026 09:12 12.03.2026 09:14 -1 230,00 ₸ Продукты 5432
14.03.2026 17:20 15.03.2026 10:00 −7 650,35 ₽ −7 650,35 ₽ Заправка АЗС **** 7777
Итого поступлений за период +999,00 ₽
Остаток на конец периода 100 000,00 ₽''');
    expect(table.unreadable, 1);
    final row = table
        .read(account: 'sf-card', cards: {'7777': 'sf-cash'})
        .drafts
        .single;
    expect(row.accountId, 'sf-cash');
    expect(row.signedMinor, -765035);
    expect(row.merchant, 'Заправка АЗС');
  });
  test(
    'newly recognized rows cannot take a file identity from an earlier parser',
    () async {
      final statement = parse('''$tbank
02.03.2026 10:17:07 03.03.2026 09:00 −1 234,56 ₽ -1234.56 RUB Лента *7777
03.03.2026 18:25 -1 234,56 ₽ Кафе 1111
04.03.2026 18:25 -1 234,56 ₽ Кафе 1111''');
      final data = statement.read(account: 'sf-card');
      expect(data.drafts, hasLength(3));
      final v103key = digestBytes(utf8.encode('${statement.hash}/0/1'));
      expect(data.drafts[1].fileHash, v103key);
      expect(data.drafts.map((row) => row.fileHash).toSet(), hasLength(3));
      final db = await financeFixture();
      addTearDown(db.close);
      final ledger = LedgerService(db);
      final first = await ledger.save(data.drafts[1], confirmed: true);
      final result = await ledger.saveBatch(data.drafts, confirmed: true);
      expect(result.entries[1].state, ImportState.duplicate);
      expect(result.entries[1].tx, first.tx);
      expect((await db.select(db.transactions).get()), hasLength(3));
      final again = await ledger.saveBatch(data.drafts, confirmed: true);
      expect(
        again.entries.every((e) => e.state == ImportState.duplicate),
        isTrue,
      );
    },
  );
  test('prefix currencies and malformed competing amounts never become ruble expenses', () {
    final table = parse('''$tbank
02.03.2026 10:17   USD −1,00 Платёж 4242
02.03.2026 10:18   € +2,47 Исправление 4242
02.03.2026 10:19   −2,50 ₽ +8 ₽ Сбор 4242
02.03.2026 10:20   −12,01 ₽ −12,02 ₽ Суммы отличаются 4242
02.03.2026 10:21   −1,00 рубль Метро 4242
02.03.2026 10:22   +2,00 рубля Возврат 4242
''');
    expect(table.unreadable, 4);
    final rows = table.read(account: 'sf-card').drafts;
    expect(rows.map((d) => d.signedMinor), [-100, 200]);
    expect(rows.map((d) => d.merchant), ['Метро', 'Возврат']);
  });
  test('invalid date fields and excessive PDF volume are bounded', () {
    expect(
      () =>
          parse(List.filled(20011, '05.03.2026 08:30 -1,00 ₽ Тест').join('\n')),
      throwsFormatException,
    );
    expect(() => parse('0' * 1000001), throwsFormatException);
    expect(
      () => parse('Выписка\n19.11.2026 21:00 -20,01 € Файл'),
      throwsFormatException,
    );
  });
}
