import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';

const ofdExample = '''
Кассовый чек № 123
ООО «Лента»
ИНН продавца: 1234567890
Дата 21.12.2025 09:14:38
1. Курица охлаждённая 1,250 кг x 320,00 = 400,00
2. Молоко 2,5%
2 шт. × 80,50 = 161,00
Порошок стиральный 139.00 × 1 шт = 139.00
Сумма НДС 50,00
ИТОГ: 700,00 ₽
Банковской картой 700,00
ФН № 1234567890123456 ФД: 12 ФПД: 0071
Спасибо за покупку!
''';
const taxQr = 't=20251221T0914&s=700.00&fn=1234567890123456&i=12&fp=0071&n=1';
void main() {
  const parser = ReceiptParser();
  test(
    'OFD printed lines keep units, quantity, price, totals and fiscal identity',
    () {
      final d = parser.parse(ofdExample).single;
      expect(d.totalMinor, 70000);
      expect(d.merchant, 'Лента');
      expect(d.inn, '1234567890');
      expect(d.date, DateTime(2025, 12, 21, 9, 14, 38));
      expect(d.paymentMethod, 'Банковской картой');
      expect(d.fn, '1234567890123456');
      expect(d.fp, '0071');
      expect(d.fd, '12');
      expect(d.items.map((e) => e.name), [
        'Курица охлаждённая',
        'Молоко 2,5%',
        'Порошок стиральный',
      ]);
      expect(d.items.map((e) => e.quantityMicros), [1250000, 2000000, 1000000]);
      expect(d.items.map((e) => e.priceMinor), [32000, 8050, 13900]);
      expect(d.items.first.unit, 'кг');
      expect(d.itemTotal, 70000);
      expect(d.needsReview, isFalse);
    },
  );
  test(
    'Tabs and HTML cells, discount, hidden elements and no remote retrieval',
    () {
      const html = '''
    <!DOCTYPE html><body><h1>Электронный чек</h1>
    <p>Пятерочка</p><p>02.10.2026 10:11</p>
    <script>Итого: 500.00</script><img src="http://127.0.0.1">
    <p style="display: none">Итого: 2,00</p><div hidden>Итого: 3,00</div>
    <table><tr><th>Товар</th><th>Кол-во</th><th>Цена</th><th>Скидка</th><th>Всего</th></tr>
    <tr><td>Рыба &amp; лёд</td><td>0.5 кг</td><td>180,00 ₽</td><td>5,00</td><td>85,00</td></tr>
    <tr><td>Вода</td><td>20,00</td><td>2 шт</td><td></td><td>40,00</td></tr>
    <tr><td>ИТОГО</td><td>125,00&nbsp;руб.</td></tr></table>
    </body>''';
      final draft = parser.parse(html, source: DraftSource.gmail).single;
      expect(draft.merchant, 'Пятёрочка');
      expect(draft.items.map((e) => e.name), ['Рыба & лёд', 'Вода']);
      expect(draft.items.first.discountMinor, 500);
      expect(draft.items.last.priceMinor, 2000);
      expect(draft.items.last.unit, 'шт');
      expect(draft.itemTotal, 12500);
      expect(draft.needsReview, isFalse);
      expect(ReceiptParser.plainHtml(html), isNot(contains('127.0.0.1')));
      expect(ReceiptParser.plainHtml(html), isNot(contains('500.00')));
    },
  );
  test('Preserves literal merchant, unitemized total, returns and date uncertainty', () {
    final d = parser
        .parse(
          'Продавец: Кофейня Москва\nЧек возврата\nИтоговая сумма\n1 250,3 руб.',
          received: DateTime(2025, 11, 15),
        )
        .single;
    expect(d.merchant, 'Кофейня Москва');
    expect(d.kind, FlowKind.refund);
    expect(d.totalMinor, 125030);
    expect(d.items, isEmpty);
    expect(d.dateOnly, isTrue);
    expect(d.needsReview, isTrue);
  });
  test('Grocery, market, gas and delivery merchant spellings', () {
    for (final vendor in [
      'Лента',
      'Магнит',
      'Озон',
      'Перекресток',
      'Яндекс Маркет',
      'Лукойл',
      'Яндекс Еда',
      'Ресторан Рыба',
    ]) {
      final d = parser
          .parse('Электронный чек\n$vendor\n01.12.2025\nИТОГ = 1200')
          .single;
      expect(d.merchant, isNot('Кассовый чек'));
      expect(d.items, isEmpty);
      expect(d.totalMinor, 120000);
    }
  });
  test('A QR does not invent a merchant or contents and cannot auto-post', () {
    final d = parser.parseQr(taxQr);
    expect(d.needsReview, isTrue);
    expect(d.items, isEmpty);
    expect(d.fiscal, isTrue);
    expect(d.date, DateTime(2025, 12, 21, 9, 14));
    expect(d.totalMinor, 70000);
    expect(() => d.validate(), throwsFormatException);
    expect(parser.parse('https://example.org/?$taxQr').single.fp, '0071');
    expect(
      parser.parseQr(taxQr.replaceFirst('&n=1', '&n=2')).kind,
      FlowKind.refund,
    );
    expect(() => parser.parseQr('$taxQr&s=1'), throwsFormatException);
    expect(
      () => parser.parseQr(taxQr.replaceFirst('20251221', '20251321')),
      throwsFormatException,
    );
    expect(
      () => parser.parseQr(taxQr.replaceFirst('0071', 'bad')),
      throwsFormatException,
    );
  });
  test('QR conflict and OCR are presented for review', () {
    expect(
      parser
          .parse('$ofdExample\n${taxQr.replaceFirst('700.00', '100.00')}')
          .single
          .needsReview,
      isTrue,
    );
    expect(parser.parse(ofdExample, ocr: true).single.needsReview, isTrue);
    expect(
      parser
          .parse(ofdExample.replaceFirst('ИТОГ: 700,00', 'ИТОГ: 300,00'))
          .single
          .ambiguousTotal,
      isTrue,
    );
  });
  test('FNS json archive, minor units and seller data', () {
    final data = {
      'ticket': {
        'document': {
          'receipt': {
            'user': 'ООО Фрукты',
            'retailPlace': 'Магнит',
            'userInn': '1234567890  ',
            'dateTime': '2026-03-03T11:20:00',
            'operationType': 2,
            'totalSum': 10100,
            'ecashTotalSum': 10100,
            'items': [
              {
                'name': 'Бананы',
                'quantity': 0.505,
                'price': 20000,
                'sum': 10100,
                'measureOfQuantity': 11,
              },
            ],
            'fiscalDriveNumber': '1234500',
            'fiscalDocumentNumber': 438,
            'fiscalSign': 8237,
          },
        },
      },
    };
    final doc = parser.parse(jsonEncode([data, data]), fileHash: 'a' * 64);
    final d = doc.first;
    expect(d.merchant, 'Магнит');
    expect(d.kind, FlowKind.refund);
    expect(d.inn, '1234567890');
    expect(d.fd, '438');
    expect(d.items.single.quantityMicros, 505000);
    expect(d.items.single.unit, 'кг');
    expect(d.totalMinor, 10100);
    expect(d.needsReview, isFalse);
    expect(doc.last.fileHash, isNot(d.fileHash));
  });
  test('Structured ChatGPT imports cannot assign protected fields or fractional kopecks', () {
    const draft = {
      'merchant': 'Кафе',
      'date': '2024-12-01',
      'totalMinor': 999,
      'items': [
        {'name': 'Чай', 'totalMinor': 999},
      ],
    };
    String text(Map row) => jsonEncode({
      'format': 'shocknight.import',
      'version': 1,
      'operations': [row],
    });
    final d = parser.parse(text(draft)).single;
    expect(d.items.single.name, 'Чай');
    expect(d.needsReview, isTrue);
    expect(d.source, DraftSource.structured);
    for (final fields in [
      {'source': 'gmail'},
      {'needsReview': false},
      {'totalMinor': 100.5},
      {'totalMinor': -1},
      {'currency': 'USD'},
      {'kind': 'bad'},
      {
        'items': [
          {'name': 'A', 'totalMinor': 100, 'sql': 'UPDATE'},
        ],
      },
    ]) {
      expect(
        () => parser.parse(text({...draft, ...fields})),
        throwsFormatException,
      );
    }
  });
  test('Malformed documents, conflicting totals, impossible dates and excessive sizes', () {
    for (final t in [
      'Скидка 123,00\n01.12.2025',
      '01.12.2025\nИтого: 79\nК оплате: 88',
      'Лента\nИтого: 88',
      '31.02.2025\nИтого 100',
      '31.01.2025\nИтого: 0',
      '[{}]',
      'null',
      '',
      'A' * 2000001,
    ]) {
      expect(() => parser.parse(t), throwsFormatException);
    }
  });
  test('Table columns use supplied headings to distinguish unit price and quantity', () {
    final d = parser
        .parse(
          'Магнит\n01.01.2026\nНаименование\tЦена\tКоличество\tСумма\nВода питьевая\t45,50\t2\t91,00\nИтого: 91,00',
        )
        .single;
    expect(d.items.single.priceMinor, 4550);
    expect(d.items.single.quantityMicros, 2000000);
  });
  test('Unlabeled numbers without unit cues are stored as amounts, no guessed units', () {
    final d = parser
        .parse(
          'Кассовый чек\nПятёрочка\n01.01.2026\nБумага 100.00 x 2 = 200.00\nИтого: 200.00',
        )
        .single;
    expect(d.items.single.totalMinor, 20000);
    expect(d.items.single.priceMinor, isNull);
    expect(d.items.single.quantityMicros, isNull);
  });
}
