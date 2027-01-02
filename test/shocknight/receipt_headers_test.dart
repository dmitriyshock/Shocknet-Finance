import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';

void main() {
  const parser = ReceiptParser();
  const identity = 'ФН 9999078900000001\nФД 81239\nФП 1234567890';
  String sample(String lines) =>
      'Кассовый чек\n$lines\nИТОГО: 45,00\n$identity';

  test(
    'a product or ad is never chosen as the seller of a trusted receipt',
    () {
      for (final line in [
        'Магнит на холодильник 45,00',
        'Лента изоляционная 45,00',
        'Самокат детский 1 шт x 45 = 45',
        'Ozon Батарейки 45,00',
        'Магнит 1 шт. × 45,00 = 45,00',
        'Товар: Перекресток\nКоличество: 1 шт\nЦена: 45,00\nСумма: 45,00',
        'Самокат\nКоличество: 1 шт\nЦена: 45,00\nСумма: 45,00',
        'Наименование | Цена | Сумма\nЛента | 45,00 | 45,00',
        'Подарок от Ленты',
        'Бонусная карта Пятёрочки',
        'Получайте скидки на ozon.ru',
        'https://lenta.ru',
        'Самокат в подарок',
        'Магнит 45',
      ]) {
        final result = parser.parse(sample('11.12.2026 10:17\n$line')).single;
        expect(result.merchant, 'Кассовый чек', reason: line);
        expect(result.needsReview, isTrue, reason: line);
        expect(result.totalMinor, 4500);
      }
    },
  );

  test('identified sellers survive ambiguous titles and links in the basket', () {
    for (final vendor in {
      'Магазин: Книги и игры': 'Книги и игры',
      'Продавец:\nООО «Мой дом»': 'ООО «Мой дом»',
      'Наименование организации\tИП Орлова': 'ИП Орлова',
      'Место расчётов: Пункт обмена\nПродавец: ООО «Дом»': 'ООО «Дом»',
      'Наш магазин на ozon.ru\nООО «Дом»': 'ООО «Дом»',
      'Кассовый чек от Пятёрочки': 'Пятёрочка',
      'Чек магазина «Магнит»': 'Магнит',
      'Электронный чек от Ленты': 'Лента',
      'Лента № 567': 'Лента',
      'АО «Перекрёсток»': 'Перекрёсток',
      'Яндекс Маркет': 'Яндекс Маркет',
      'АЗС Лукойл №19': 'Лукойл',
      'Кафе Сирень': 'Кафе Сирень',
    }.entries) {
      final d = parser
          .parse(
            sample(
              '${vendor.key}\nДата 02.12.2026 14:31\nМагнит на холодильник 45,00',
            ),
          )
          .single;
      expect(d.merchant, vendor.value, reason: vendor.key);
      expect(d.items.single.name, 'Магнит на холодильник');
      expect(d.needsReview, isFalse, reason: vendor.key);
    }
  });

  test('prefer date of settlement to order, dispatch, delivery and promotional dates', () {
    for (final header in [
      'Дата заказа 08.12.2026 06:55\nДата покупки: 09.12.2026 12:23',
      'Оформлен 08.12.2026 12:00\nДата расчёта 09.12.26 Время: 12:23',
      'Доставка 10.12.2026\nДата оплаты:\n9 декабря 2026 г. в 12:23',
      'Срок действия до 01.01.2027\nДата и время чека 09.12.2026 12:23',
      'Кассовый чек № 204 от 09.12.2026 12:23\nСкидка до 14.12.2026',
      'Дата регистрации 01.12.2026\nДата: 09.12.2026\nВремя: 12:23',
      'Акция с 01.12.2026 по 16.12.2026\n09.12.2026 12:23',
    ]) {
      final d = parser.parse(sample('Магнит\n$header')).single;
      expect(d.date, DateTime(2026, 12, 9, 12, 23), reason: header);
      expect(d.dateOnly, isFalse, reason: header);
      expect(d.needsReview, isFalse, reason: header);
    }
  });

  test(
    'combine a printed date and an adjacent time even in distinct HTML cells',
    () {
      for (final header in [
        'Дата 12.12.26\nВремя: 13:15:32',
        'Дата расчёта:\n12.12.2026\nВремя расчёта:\n13:15:32',
        '12.12.26\n13:15:32',
        'Дата: 12.12.26, время: 13:15:32',
        'Дата чека: 12.12.2026 Время: 13:15:32 МСК',
        '12 декабря 2026 года\nВремя покупки: 13:15:32',
        '12.12.2026\n12.12.2026 13:15:32',
        'Дата оплаты | 12.12.26 | 13:15:32',
      ]) {
        final d = parser.parse(sample('Магнит\n$header')).single;
        expect(d.date, DateTime(2026, 12, 12, 13, 15, 32), reason: header);
        expect(d.dateOnly, isFalse, reason: header);
        expect(d.needsReview, isFalse, reason: header);
      }
      final row = parser
          .parse(
            '<div>Кассовый чек</div><div>Лента</div>'
            '<table><tr><td>Дата расчёта</td><td>12.12.2026</td></tr>'
            '<tr><td>Время расчёта</td><td>13:15:32</td></tr></table>'
            '<p>Итого: 45,00</p>',
          )
          .single;
      expect(row.date, DateTime(2026, 12, 12, 13, 15, 32));
      expect(row.dateOnly, isFalse);
    },
  );

  test(
    'unrelated times and numeric stock references never complete a date',
    () {
      final d = parser
          .parse(sample('Лента\nДата чека: 12.12.26\nВремя доставки: 12:59'))
          .single;
      expect(d.date, DateTime(2026, 12, 12));
      expect(d.dateOnly, isTrue);
      final received = DateTime(2026, 12, 5, 11);
      for (final input in [
        'Артикул 01.02.23',
        'Оформлен 10.09.2025',
        'Дата заказа: 13.10.2026',
        'Скидка до 01.01.2027',
      ]) {
        final s = sample('Лента\n$input');
        expect(() => parser.parse(s), throwsFormatException, reason: input);
        final x = parser.parse(s, received: received).single;
        expect(x.date, received);
        expect(x.needsReview, isTrue);
        expect(x.dateOnly, isTrue);
      }
    },
  );

  test('conflicting fiscal dates or times force review, equivalent values retain seconds', () {
    for (final other in [
      '02.11.2026 10:11',
      '01.11.2026 10:12',
      '01.11.2026 10:11:33',
    ]) {
      final s = sample(
        'Пятёрочка\nДата расчёта 01.11.2026 10:11:32\nДата чека $other',
      );
      final d = parser.parse(s).single;
      expect(d.needsReview, isTrue, reason: other);
    }
    final same = parser
        .parse(
          sample(
            'Лента\nДата оплаты: 01.11.2026 10:11\nДата расчета 01.11.2026 10:11:32',
          ),
        )
        .single;
    expect(same.date, DateTime(2026, 11, 1, 10, 11, 32));
    expect(same.needsReview, isFalse);
  });

  test(
    'ISO offsets represent instants, impossible local clocks require review',
    () {
      for (final offset in ['+03:00', '-04:00', 'Z']) {
        final date = '2026-03-16T23:11:12$offset';
        final d = parser.parse(sample('Лента\nДата: $date')).single;
        expect(d.date, DateTime.parse(date).toLocal());
        expect(d.dateOnly, isFalse);
      }
      for (final invalid in [
        '2026-01-03T22:41:59+15:30',
        '30.02.26 01:00',
        '19.12.26\nВремя: 25:02',
      ]) {
        expect(
          () => parser.parse(sample('Магнит\nДата чека: $invalid')),
          throwsFormatException,
          reason: invalid,
        );
      }
    },
  );

  test('invisible joins cannot create a receipt amount or fiscal identity', () {
    for (final mark in ['\u200b', '\u200f', '\u202e', '\u2067', '\ufeff']) {
      final s = sample('Лента\nДата чека: 12.12.2026');
      expect(
        () => parser.parse(s.replaceFirst('45,00', '4${mark}5,00')),
        throwsFormatException,
      );
      expect(
        () => parser.parse(s.replaceFirst('81239', '8${mark}1239')),
        throwsFormatException,
      );
      expect(
        () => parser.parse(
          '<div>Лента</div><p>12.12.2026</p><p>Итого: 4&#8203;5,00</p>',
        ),
        throwsFormatException,
      );
      expect(parser.parse('$mark$s$mark').single.totalMinor, 4500);
    }
  });

  test('a printed date of an unknown kind stays in review', () {
    final d = parser.parse(sample('Лента\nСобытие: 12.12.2026 10:11')).single;
    expect(d.needsReview, isTrue);
  });
}
