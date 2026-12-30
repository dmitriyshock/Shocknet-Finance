import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';

import 'receipt_parser_test.dart' show ofdExample, taxQr;

void main() {
  const parser = ReceiptParser();
  final multiple = throwsA(
    isA<FormatException>().having(
      (e) => e.message,
      'reason',
      'multiple_receipts',
    ),
  );

  test('conflicting fiscal fields on one line or in an HTML body are not one purchase', () {
    for (final extra in [
      'ФН: 1234567890123457',
      '${'x' * 1050} ФД 1234',
      'ФД 13',
      'ФП 000072',
      'ФПД: 8790',
      'Номер фискального документа: 00000000013',
      'ИНН продавца 1234567899',
      'Фискальный признак документа: 11',
    ]) {
      expect(
        () => parser.parse('$ofdExample\n$extra'),
        multiple,
        reason: extra,
      );
      expect(
        () => parser.parse('$ofdExample\n$extra\n$taxQr'),
        multiple,
        reason: 'a QR must not suppress a fiscal conflict for $extra',
      );
    }
    expect(
      () => parser.parse(
        '<div>$ofdExample</div><table><tr><td>ФД</td><td>13</td></tr></table>',
      ),
      multiple,
    );
    expect(() => parser.parse('$ofdExample\nФД 12 ФД 13'), multiple);
  });

  test(
    'fiscal prefixes, punctuated abbreviations and duplicate labels agree',
    () {
      final d = parser
          .parse('$ofdExample\nФД 000012\nФП 71\nИНН 1234567890')
          .single;
      expect(d.needsReview, isFalse);
      expect(d.fd, '12');
      expect(d.fp, '0071');
      const full = '''Заводской номер фискального накопителя: 1234567890123456
Номер фискального документа: 000012
Фискальный признак документа: 0071''';
      for (final labels in [
        full,
        '№ ФН 1234567890123456 № ФД 000012 ФПД № 0071',
        'Номер ФН: 1234567890123456\nФД №: 000012\nФП: 0071',
      ]) {
        final result = parser
            .parse(
              ofdExample.replaceFirst(
                'ФН № 1234567890123456 ФД: 12 ФПД: 0071',
                labels,
              ),
            )
            .single;
        expect(result.fn, '1234567890123456');
        expect(result.fd, '000012');
        expect(result.fp, '0071');
      }
    },
  );

  test('a supplier tax number is not the seller tax number', () {
    final r = parser.parse('$ofdExample\nИНН поставщика: 7777777777').single;
    expect(r.inn, '1234567890');
    expect(r.needsReview, isFalse);
  });
}
