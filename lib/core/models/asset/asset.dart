import 'package:monekin/core/database/app_db.dart';

class Asset extends AssetInDB {
  final CurrencyInDB currency;

  Asset({
    int? initialValueMinor,
    int? initialValueScale,
    required super.id,
    required super.name,
    required super.initialValue,
    required super.creationDate,
    required this.currency,
    required super.assetType,
    super.description,
    super.linkedDebtId,
  }) : super(
         initialValueMinor:
             initialValueMinor ??
             MinorUnits.fromMajor(
               initialValue,
               MinorUnits.scale(currency.decimalPlaces),
             ),
         initialValueScale:
             initialValueScale ?? MinorUnits.scale(currency.decimalPlaces),
         currencyId: currency.code,
       );

  static Asset fromDB(AssetInDB asset, CurrencyInDB currency) => Asset(
    id: asset.id,
    name: asset.name,
    initialValue: asset.initialValue,
    creationDate: asset.creationDate,
    currency: currency,
    description: asset.description,
    assetType: asset.assetType,
    linkedDebtId: asset.linkedDebtId,
  );
}
