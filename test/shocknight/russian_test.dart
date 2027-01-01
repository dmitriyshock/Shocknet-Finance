import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/models/currency/currency_type.enum.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

Map<String, String> _messages(String lang) {
  final tree = jsonDecode(File('lib/i18n/json/$lang.json').readAsStringSync());
  final result = <String, String>{};
  void collect(Object? value, String path) {
    if (value is String) {
      result[path] = value;
    } else if (value is Map) {
      for (final entry in value.entries) {
        collect(entry.value, '$path.${entry.key}');
      }
    } else if (value is List) {
      for (final (i, item) in value.indexed) {
        collect(item, '$path[$i]');
      }
    }
  }

  collect(tree, '');
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Russian translations cover all keys and placeholders in the reference locale', () {
    final reference = _messages('en'), russian = _messages('ru');
    expect(russian.keys.toSet(), reference.keys.toSet());
    final variable = RegExp(r'\{\{\s*([^}]+?)\s*\}\}');
    Set<String> arguments(String s) =>
        variable.allMatches(s).map((m) => m[1]!).toSet();
    for (final entry in russian.entries) {
      final path = entry.key;
      expect(entry.value.trim(), isNotEmpty, reason: path);
      expect(arguments(entry.value), arguments(reference[path]!), reason: path);
    }
  });
  test('legacy currency labels are localized in Russian', () async {
    await LocaleSettings.setLocale(AppLocale.ru);
    expect(CurrencyType.values.map((type) => type.localizedName(t)), [
      'Обычная валюта',
      'Криптовалюта',
      'Другое',
    ]);
    expect(t.sf.transaction_info, 'Подробности');
    expect(t.sf.select_currency_type, 'Выберите тип валюты');
    expect(t.sf.amount_example, contains('200,50'));
    expect(t.categories.unknown, 'Неизвестная категория');
  });
}
