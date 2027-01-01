import 'package:material_ui/material_ui.dart' show Icons, IconData;
import 'package:monekin/i18n/generated/translations.g.dart';

enum CurrencyType {
  fiat(0),
  crypto(1),
  custom(2);

  final int dbValue;
  const CurrencyType(this.dbValue);

  static CurrencyType fromDb(int value) =>
      CurrencyType.values.firstWhere((e) => e.dbValue == value);

  String localizedName(Translations t) => switch (this) {
    CurrencyType.fiat => t.currencies.types.fiat,
    CurrencyType.crypto => t.currencies.types.crypto,
    CurrencyType.custom => t.currencies.types.other,
  };

  IconData get icon {
    switch (this) {
      case CurrencyType.fiat:
        return Icons.attach_money;
      case CurrencyType.crypto:
        return Icons.currency_bitcoin;
      case CurrencyType.custom:
        return Icons.category;
    }
  }
}
