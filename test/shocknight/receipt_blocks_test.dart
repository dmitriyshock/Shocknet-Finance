import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';

const verticalOFD = '''
Кассовый чек
Лента
ИНН продавца 1234567890
Дата расчёта 21.12.2025 09:14:38
Наименование предмета расчёта:
Креветки варёные 70/90
Количество: 0,625 кг
Цена за единицу: 1 199,20 ₽
Ставка НДС: 10%
Скидка: -49,50 руб.
Сумма со скидкой: 700,00 ₽
Товар: Средство для посуды
Цена: 84.50
Кол-во: 2
Ед. изм.: шт.
Сумма позиции: 169,00
ИТОГО: 869,00 ₽
Безналичными 869,00 ₽
ФН 1234567890123456 ФД 5041 ФП 0001079
''';

void main() {
  const parser = ReceiptParser();
  test('vertical item blocks preserve only printed values, line discount and order', () {
    final d = parser.parse(verticalOFD).single;
    expect(d.items.map((v) => v.name), [
      'Креветки варёные 70/90',
      'Средство для посуды',
    ]);
    expect(d.items.map((v) => v.quantityMicros), [625000, 2000000]);
    expect(d.items.map((v) => v.unit), ['кг', 'шт.']);
    expect(d.items.map((v) => v.priceMinor), [119920, 8450]);
    expect(d.items.map((v) => v.discountMinor), [4950, 0]);
    expect(d.items.map((v) => v.totalMinor), [70000, 16900]);
    expect(
      d.discountMinor,
      0,
      reason: 'a single line discount is not a document discount',
    );
    expect(d.itemTotal, 86900);
    expect(d.needsReview, isFalse);
  });
  test(
    'OFD label and value cells can be vertical instead of a heading row',
    () {
      const mail = '''
<div>Пятёрочка</div><div>Кассовый чек</div><p>31.10.2026 15:04</p>
<table>
<tr><td>Название товара</td><td>Сыр 45%</td></tr>
<tr><td>Кол-во</td><td>2 шт.</td></tr>
<tr><td>Цена</td><td>134,80 ₽</td></tr>
<tr><td>Сумма</td><td>269,60 ₽</td></tr>
</table>
<div>Итого 269,60 ₽</div>
''';
      final d = parser.parse(mail).single;
      expect(d.items.single.name, 'Сыр 45%');
      expect(d.items.single.quantityMicros, 2000000);
      expect(d.items.single.priceMinor, 13480);
      expect(d.items.single.totalMinor, 26960);
      expect(d.needsReview, isFalse);
    },
  );
  test('a printed calculation may carry onto a separate amount line', () {
    const paper = '''
Перекрёсток
Кассовый чек
28.04.2026 21:53
1. Кефир 3,2%
2 шт. × 74,50 ₽
= 149,00 ₽
2. Яблоки 0,750 кг x 140,00
105,00 руб.
Чай с мятой
25.10 × 2 шт.
= 50,20
Итого: 304,20 ₽
''';
    final d = parser.parse(paper).single;
    expect(d.items.map((e) => e.name), ['Кефир 3,2%', 'Яблоки', 'Чай с мятой']);
    expect(d.items.map((e) => e.totalMinor), [14900, 10500, 5020]);
    expect(d.items.map((e) => e.quantityMicros), [2000000, 750000, 2000000]);
    expect(d.items.map((e) => e.priceMinor), [7450, 14000, 2510]);
    expect(d.needsReview, isFalse);
  });
  test(
    'cash register fields on separate lines can have a numbered product title',
    () {
      final d = parser.parse('''
Магнит
Кассовый чек
04.02.2026 11:15
1. Овсяные хлопья
Кол-во
1 шт
Цена
89,99 руб.
Стоимость
89,99 руб.
Итого:
89,99 руб.
''').single;
      expect(d.items.single.name, 'Овсяные хлопья');
      expect(d.items.single.quantityMicros, 1000000);
      expect(d.items.single.totalMinor, 8999);
      expect(d.needsReview, isFalse);
    },
  );
  test('missing amount, quantity, conflicting details or competing units require review', () {
    for (final broken in [
      verticalOFD.replaceFirst('Сумма со скидкой: 700,00 ₽', ''),
      verticalOFD.replaceFirst('0,625 кг', ''),
      verticalOFD.replaceFirst(
        'Количество: 0,625 кг',
        'Количество: 0,625 кг\nКоличество: 1',
      ),
      verticalOFD.replaceFirst(
        'Количество: 0,625 кг',
        'Количество: 0,625 кг\nЕд. изм.: шт.',
      ),
      verticalOFD.replaceFirst('1 199,20 ₽', '1 199,203 ₽'),
    ]) {
      final d = parser.parse(broken).single;
      expect(d.needsReview, isTrue);
      expect(d.items.every((v) => v.name != 'Креветки варёные 70/90'), isTrue);
      expect(d.items.single.name, 'Средство для посуды');
      expect(d.totalMinor, 86900);
    }
    final mismatch = parser
        .parse(verticalOFD.replaceFirst('0,625 кг', '1 кг'))
        .single;
    expect(mismatch.items.first.totalMinor, 70000);
    expect(mismatch.needsReview, isTrue);
  });
  test(
    'a summary does not invent a product, price or lines from ads and totals',
    () {
      final d = parser.parse('''
Ozon
Кассовый чек
01.01.2026 10:34
Количество: 2 шт.
Цена: 45,00 ₽
Общая скидка: 7,30
Итого: 90,00 руб.
Товар: Предложение недели
Количество: 1 шт
Цена: 90,00
Сумма: 90,00
''').single;
      expect(d.items, isEmpty);
      expect(d.discountMinor, 730);
      expect(d.totalMinor, 9000);
    },
  );
  test('an explicitly priced good with a discount does not swallow the document discount', () {
    final d = parser
        .parse(
          verticalOFD.replaceFirst('ИТОГО:', 'Общая скидка: 49,50 ₽\nИТОГО:'),
        )
        .single;
    expect(d.discountMinor, 4950);
    expect(d.items.first.discountMinor, 4950);
    expect(d.itemTotal, d.totalMinor);
  });
}
