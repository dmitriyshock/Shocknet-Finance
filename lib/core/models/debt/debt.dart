import 'package:material_ui/material_ui.dart' show IconData, Icons;
import 'package:monekin/core/database/app_db.dart';

class Debt extends DebtInDB {
  final CurrencyInDB currency;

  Debt({
    int? initialAmountMinor,
    int? initialAmountScale,
    required super.id,
    required super.name,
    required super.startDate,
    required this.currency,
    required super.iconId,
    required super.initialAmount,
    required super.type,
    super.endDate,
  }) : super(
         initialAmountMinor:
             initialAmountMinor ??
             MinorUnits.fromMajor(
               initialAmount,
               MinorUnits.scale(currency.decimalPlaces),
             ),
         initialAmountScale:
             initialAmountScale ?? MinorUnits.scale(currency.decimalPlaces),
         currencyId: currency.code,
       );

  /// The icon that represents this entity
  static IconData get icon => Icons.payments_rounded;
}
