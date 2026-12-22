import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';

import 'receipt_parser_test.dart' show ofdExample, taxQr;

void main() {
  const parser = ReceiptParser();
  test('Nested OFD cells keep price, weight, discount and VAT separate', () {
    const letter = '''
    <div>Электронный чек</div><div>Перекрёсток</div>
    <div>Дата расчёта 12.06.2026 14:31</div>
    <table><tr>
      <th>№</th><th><div>Наименование</div><div>товара</div></th>
      <th>Цена, ₽</th><th>Кол-во</th><th>Ед. изм.</th>
      <th>Скидка</th><th>Сумма, ₽</th><th>Ставка НДС</th>
    </tr><tr>
      <td>1</td><td><div>Картофель</div><div>мытый</div></td>
      <td>100,00</td><td>1,230</td><td>кг</td><td>-3,00</td>
      <td><span>120,00</span>&nbsp;₽</td><td>10%</td>
    </tr><tr>
      <td>2</td><td>Сливки 20%</td><td>90.30</td><td>2</td>
      <td>шт</td><td></td><td>180,60</td><td>10%</td>
    </tr></table><p>Сумма по чеку 300,60 ₽</p>''';
    final d = parser.parse(letter).single;
    expect(d.items.map((v) => v.name), ['Картофель мытый', 'Сливки 20%']);
    expect(d.items.map((v) => v.totalMinor), [12000, 18060]);
    expect(d.items.map((v) => v.quantityMicros), [1230000, 2000000]);
    expect(d.items.map((v) => v.priceMinor), [10000, 9030]);
    expect(d.items.first.unit, 'кг');
    expect(d.items.first.discountMinor, 300);
    expect(d.items.last.discountMinor, 0);
    expect(d.needsReview, isFalse);
    expect(d.itemTotal, d.totalMinor);
  });
  test(
    'Marketplace summary before the item table preserves literal amounts',
    () {
      const mail = '''
    Ozon
    Кассовый чек
    9 ноября 2026 г. в 12:04
    Итого к оплате: 1 199,18 руб.
    Название товара | Артикул | Стоимость | НДС
    Электронные весы | Q4 | 1 099,18 | 20%
    Чехол | A1 | 100,00 | 20%
    Бонусы 40,00
    ''';
      final d = parser.parse(mail).single;
      expect(d.merchant, 'Ozon');
      expect(d.items.map((v) => v.name), ['Электронные весы', 'Чехол']);
      expect(d.items.first.priceMinor, isNull);
      expect(d.items.first.quantityMicros, isNull);
      expect(d.itemTotal, 119918);
      expect(d.date, DateTime(2026, 11, 9, 12, 4));
      expect(d.dateOnly, isFalse);
    },
  );
  test(
    'Digit-only year needs a time or a date label to be treated as a date',
    () {
      final d = parser
          .parse('Магнит\nКассовый чек\n06.12.26 18:07\nИтого: 31')
          .single;
      expect(d.date, DateTime(2026, 12, 6, 18, 7));
      expect(
        () => parser.parse('Остатки\nАртикул 01.05.26\nИтого 450'),
        throwsFormatException,
      );
      expect(
        () => parser.parse('Лента\n31 февраля 2026\nИтого 100'),
        throwsFormatException,
      );
    },
  );
  test(
    'Store labels do not discard food and electronics as payment metadata',
    () {
      final d = parser.parse('''
    Лента
    Кассовый чек
    01.02.2026
    Картофель 89,99
    Картофельные чипсы 100,01
    Электронная книга 1 250,00
    Карта покупателя 13,00
    Сумма скидки 20,00
    Итого: 1440,00
    ''').single;
      expect(d.items.map((i) => i.name), [
        'Картофель',
        'Картофельные чипсы',
        'Электронная книга',
      ]);
      expect(d.itemTotal, 144000);
      expect(d.discountMinor, 2000);
    },
  );
  test('Missing or inconsistent tabular fields cannot become reliable invented details', () {
    final d = parser.parse('''
    Кассовый чек
    Магнит
    01.03.2026
    Наименование|Кол-во|Цена|Сумма|НДС
    Сок|2 шт|20,00|95,00|10%
    Вода|2|55,00||20%
    Итого 95,00
    ''').single;
    expect(d.items.single.name, 'Сок');
    expect(d.items.single.totalMinor, 9500);
    expect(d.needsReview, isTrue);
  });
  test('Separate tables and promotional rows do not become food', () {
    const receipt = '''
    <div>Кассовый чек</div><div>Пятёрочка</div><div>12.01.2026</div>
    <table><tr><th>Товар</th><th>Сумма</th></tr>
      <tr><td>Груша</td><td>150,00</td></tr></table>
    <p>Итого: 150 руб.</p>
    <table><tr><td>Специальное предложение</td><td>200,00</td></tr></table>''';
    expect(parser.parse(receipt).single.items.single.name, 'Груша');
  });
  test('A different QR identity, operation or date never replaces printed facts silently', () {
    for (final other in [
      taxQr.replaceFirst('0071', '98'),
      taxQr.replaceFirst('&n=1', '&n=2'),
      taxQr.replaceFirst('20251221', '20251219'),
      taxQr.replaceFirst('&i=12', '&i=33'),
    ]) {
      final result = parser
          .parse('$ofdExample\n$other', source: DraftSource.gmail)
          .single;
      expect(result.needsReview, isTrue);
      expect(result.fp, '0071');
      expect(result.fd, '12');
      expect(result.kind, FlowKind.expense);
      expect(result.date, DateTime(2025, 12, 21, 9, 14, 38));
    }
    final result = parser.parse('$ofdExample\n$taxQr').single;
    expect(result.needsReview, isFalse);
    expect(result.date.second, 38);
    final secondCode = taxQr.replaceFirst('0071', '98');
    expect(() => parser.parse('$taxQr\n$secondCode'), throwsFormatException);
  });
  test('Same fiscal QR twice is not two separate receipts', () {
    expect(parser.parse('$taxQr\n$taxQr'), hasLength(1));
  });
}
