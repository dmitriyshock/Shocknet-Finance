import 'package:flutter/services.dart';
import 'package:monekin/core/database/utils/minor_units.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

List<TextInputFormatter> get twoDecimalDigitFormatter =>
    decimalDigitFormatter(2);

/// Older forms bind dot-decimal controller text to calculators. Accept
/// either separator and whole pasted groups. Never keep a numeric prefix of
/// malformed input. Preserve intermediate "-", "." and trailing separators.
List<TextInputFormatter> decimalDigitFormatter(
  int decimalPlaces, {
  bool allowNegative = false,
}) {
  final sign = allowNegative ? '-?' : '';
  final fraction = decimalPlaces > 0 ? '(?:[.]\\d{0,$decimalPlaces})?' : '';
  final valid = RegExp('^$sign\\d*$fraction\$');
  return [
    TextInputFormatter.withFunction((previous, next) {
      if (next.text.length > 100) return previous;
      var text = next.text.replaceAll('−', '-').replaceAll(',', '.');
      if (text.contains(RegExp(r'\s'))) {
        try {
          text = MinorUnits.normalizedNumber(text);
        } on FormatException {
          return previous;
        }
      }
      if (!valid.hasMatch(text)) return previous;
      if (text == next.text) return next;
      if (text.length == next.text.length) return next.copyWith(text: text);
      int offset(int n) => n < 0
          ? -1
          : next.text.substring(0, n).replaceAll(RegExp(r'\s'), '').length;
      return TextEditingValue(
        text: text,
        selection: TextSelection(
          baseOffset: offset(next.selection.baseOffset),
          extentOffset: offset(next.selection.extentOffset),
          affinity: next.selection.affinity,
          isDirectional: next.selection.isDirectional,
        ),
      );
    }),
  ];
}

/// Legacy forms use double-valued domain models. Convert decimal strings
/// only after rejecting non-decimal notation, NaN and infinity.
double? readFormNumber(String? value, {int? decimalPlaces}) {
  if (value == null || value.length > 100) return null;
  try {
    var text = value.trim().replaceAll('−', '-');
    if (RegExp(r'^[+-]?[.,]\d+$').hasMatch(text)) {
      text = text.replaceFirstMapped(RegExp(r'^([+-]?)'), (m) => '${m[1]}0');
    }
    if (RegExp(r'\d[.,]$').hasMatch(text)) text = '${text}0';
    final normalized = MinorUnits.normalizedNumber(text);
    final number = double.tryParse(normalized);
    if (number == null || !number.isFinite) return null;
    if (decimalPlaces != null) {
      final exact = MinorUnits.parse(normalized, digits: decimalPlaces);
      if (exact !=
          MinorUnits.fromMajor(number, MinorUnits.scale(decimalPlaces))) {
        return null;
      }
    }
    return number;
  } on FormatException {
    return null;
  }
}

/// Budgets and goals in the existing model use two fractional digits.
String formDecimalText(double value) => MinorUnits.decimal(
  MinorUnits.fromMajor(value, 100),
  separator: LocaleSettings.currentLocale == AppLocale.ru ? ',' : '.',
).replaceFirst(RegExp(r'[.,]00$'), '');

enum ValidatorType {
  text,
  double,
  int;

  bool get isNumber => this == double || this == int;
}

String? fieldValidator(
  String? value, {
  bool isRequired = false,
  ValidatorType validator = ValidatorType.text,
  int? decimalPlaces,
}) {
  if (value == null || value.trim().isEmpty) {
    return isRequired ? t.general.validations.required : null;
  }
  if (validator == ValidatorType.int) {
    if (!RegExp(r'^[+-]?\d+$').hasMatch(value) || int.tryParse(value) == null) {
      return t.sf.invalid_integer;
    }
  } else if (validator == ValidatorType.double) {
    if (readFormNumber(value) == null) return t.sf.invalid_number;
    if (decimalPlaces != null &&
        readFormNumber(value, decimalPlaces: decimalPlaces) == null) {
      try {
        MinorUnits.parse(value, digits: decimalPlaces);
      } on FormatException catch (e) {
        if (e.message == 'precision') {
          return decimalPlaces == 0
              ? t.sf.balance_whole
              : t.sf.balance_precision(n: decimalPlaces);
        }
      }
      return t.sf.invalid_number;
    }
  }
  return null;
}
