import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/entry_editor.dart';
import 'package:monekin/core/services/shocknight/bank_reader.dart';
import 'package:monekin/core/services/shocknight/documents.dart';
import 'package:monekin/core/utils/text_field_utils.dart';

import 'home_widget_test.dart' show setupUi, testApp;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(setupUi);
  test('legacy validation accepts Russian groupings and rejects non-numeric Dart literals', () {
    for (final s in [
      '1 234,56',
      '1\u00a0234,56',
      '1\u202f234.56',
      '−1234,56',
      '+1234.56',
      '0,75',
      '-0.75',
    ]) {
      expect(
        fieldValidator(s, validator: ValidatorType.double),
        isNull,
        reason: s,
      );
    }
    for (final s in [
      '.',
      'NaN',
      'Infinity',
      '1e9',
      '1,2.3',
      '1 2,50',
      '1 234 50',
      '− 1 5',
      '1x2',
      '0xFF',
    ]) {
      expect(
        fieldValidator(s, validator: ValidatorType.double),
        t.sf.invalid_number,
        reason: s,
      );
    }
    expect(
      fieldValidator('42,2', validator: ValidatorType.int),
      t.sf.invalid_integer,
    );
    expect(
      fieldValidator('0xFF', validator: ValidatorType.int),
      t.sf.invalid_integer,
    );
    expect(fieldValidator('', validator: ValidatorType.double), isNull);
    expect(
      fieldValidator('', isRequired: true, validator: ValidatorType.double),
      t.general.validations.required,
    );
  });

  test('currency precision must round-trip exactly through older forms', () {
    expect(readFormNumber('1 234,56', decimalPlaces: 2), 1234.56);
    expect(readFormNumber(',5', decimalPlaces: 2), .5);
    expect(readFormNumber('-1,', decimalPlaces: 2), -1);
    expect(readFormNumber('1.23456789', decimalPlaces: 8), 1.23456789);
    expect(readFormNumber('90071992547409,91', decimalPlaces: 2), isNull);
    expect(readFormNumber('90071992547409,92', decimalPlaces: 2), isNull);
    expect(
      fieldValidator(
        '234,565',
        validator: ValidatorType.double,
        decimalPlaces: 2,
      ),
      t.sf.balance_precision(n: 2),
    );
    expect(
      fieldValidator(
        '234,5',
        validator: ValidatorType.double,
        decimalPlaces: 0,
      ),
      t.sf.balance_whole,
    );
  });

  test('statement parsing cannot merge amounts containing invisible controls', () {
    for (final separator in [
      '\u200b',
      '\u200f',
      '\u202e',
      '\u2067',
      '\ufeff',
    ]) {
      final csv =
          'Дата;Сумма;Описание\n02.12.2026;-1${separator}2,50;Магазин\n03.12.2026;-1 234,56;Обед';
      final json =
          '[{"date":"02.12.2026","amount":"-1${separator}2.50","description":"Кофе"},'
          '{"date":"03.12.2026","amount":"-1234.56","description":"Обед"}]';
      for (final input in [csv, json, json.replaceAll(separator, '\\u200b')]) {
        final data = BankReader.parse(DocumentInput.text(input)).single
            .read(account: 'sf-card');
        expect(data.skipped, {2: SkipReason.invalidAmount});
        expect(data.drafts.single.totalMinor, 123456);
      }
    }
  });

  test('grouping must be valid in amounts and statement cells', () {
    for (final s in [
      '2 00',
      '1 2 3',
      '03 4,67',
      '1 234 56',
      '1 234,2 0',
      '1\n35',
      '1\t23',
      '1 234  567,89',
    ]) {
      expect(() => MinorUnits.parse(s), throwsFormatException, reason: s);
      expect(() => statementAmount(s), throwsFormatException, reason: s);
    }
    for (final s in [
      '1 234,50 ₽',
      '1\u00a0234,50 руб.',
      '1\u202f234,50',
      '1234.50',
    ]) {
      expect(MinorUnits.parse(s), 123450);
      expect(statementAmount(s), 123450);
    }
    expect(MinorUnits.parse('−1 234,56 ₽'), -123456);
    expect(statementAmount('− 1 234,56 ₽'), -123456);
    expect(statementAmount('1234,56-'), -123456);
    expect(statementAmount('(1 234,56)'), -123456);
  });

  test('pasted groups are never cut to a prefix and invalid amounts never become payments', () {
    String edit(
      String s, {
      String before = '9',
      int digits = 2,
      bool signed = false,
    }) {
      final old = TextEditingValue(
        text: before,
        selection: TextSelection.collapsed(offset: before.length),
      );
      var value = TextEditingValue(
        text: s,
        selection: TextSelection.collapsed(offset: s.length),
      );
      for (final f in decimalDigitFormatter(digits, allowNegative: signed)) {
        value = f.formatEditUpdate(old, value);
      }
      expect(value.selection.extentOffset, value.text.length);
      return value.text;
    }

    expect(edit('12 345,65'), '12345.65');
    expect(edit('1 234,56'), '1234.56');
    expect(edit('−1 234,56', signed: true), '-1234.56');
    expect(edit('-42,5', signed: false), '9');
    expect(edit('12,3,7'), '9');
    expect(edit('12.453'), '9');
    expect(edit('12руб'), '9');
    expect(edit('-1.2e4'), '9');
    expect(edit('580,0', digits: 0), '9');
    expect(edit(''), '');
    expect(edit('12,'), '12.');
    expect(edit('-', signed: true), '-');
  });

  testWidgets('a pasted formula is not merged into a different total', (
    tester,
  ) async {
    final field = TextEditingController();
    addTearDown(field.dispose);
    await tester.pumpWidget(
      testApp(NumberBox(field, t.sf.amount), GlobalKey()),
    );
    await tester.pumpAndSettle();
    for (final s in [
      '12*20',
      '-999,99',
      '123,4abc5',
      '99e2',
      '1 2,34',
      '10,00 USD',
      '1/2',
      '1.2.3',
    ]) {
      await tester.enterText(find.byType(TextField), s);
      await tester.pump();
      int? minor;
      try {
        minor = MinorUnits.parse(field.text);
      } on FormatException {
        minor = null;
      }
      expect(
        minor == null || minor <= 0,
        isTrue,
        reason: '$s became ${field.text}',
      );
    }
    await tester.enterText(find.byType(TextField), '1\u202f234,50 ₽');
    await tester.pump();
    expect(MinorUnits.parse(field.text), 123450);
  });
}
