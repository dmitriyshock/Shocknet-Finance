part of '../app_db.dart';

/// Adapters for the original major-unit forms. New importers write minor units directly.
/// Only the integers and their currency scale are stored by SQLite.

AccountInDB accountRow({
  required String id,
  required String name,
  String? groupName,
  required double iniValue,
  required DateTime date,
  String? description,
  required AccountType type,
  required bool isSaving,
  required AccountTrackingMode trackingMode,
  required String iconId,
  required int displayOrder,
  String? color,
  DateTime? closingDate,
  required String currencyId,
  String? iban,
  String? swift,
  int decimals = 2,
}) {
  final scale = MinorUnits.scale(decimals);
  return AccountInDB(
    id: id,
    name: name,
    groupName: groupName,
    iniValue: iniValue,
    date: date,
    description: description,
    type: type,
    isSaving: isSaving,
    trackingMode: trackingMode,
    iconId: iconId,
    displayOrder: displayOrder,
    color: color,
    closingDate: closingDate,
    currencyId: currencyId,
    iban: iban,
    swift: swift,
    iniValueMinor: MinorUnits.fromMajor(iniValue, scale),
    iniValueScale: scale,
  );
}

TransactionInDB transactionRow({
  required String id,
  required DateTime date,
  required String accountID,
  required double value,
  String? title,
  String? notes,
  required TransactionType type,
  String? assetID,
  String? securityID,
  double? quantity,
  double? pricePerUnit,
  TransactionStatus? status,
  String? categoryID,
  String? debtId,
  String? receivingAccountID,
  double? valueInDestiny,
  required bool isHidden,
  double? locLatitude,
  double? locLongitude,
  String? locAddress,
  Periodicity? intervalPeriod,
  int? intervalEach,
  DateTime? endDate,
  int? remainingTransactions,
  int decimals = 2,
  int? destinationDecimals,
}) {
  final scale = MinorUnits.scale(decimals);
  final targetScale = MinorUnits.scale(destinationDecimals ?? decimals);
  return TransactionInDB(
    id: id,
    date: date,
    accountID: accountID,
    value: value,
    title: title,
    notes: notes,
    type: type,
    assetID: assetID,
    securityID: securityID,
    quantity: quantity,
    pricePerUnit: pricePerUnit,
    status: status,
    categoryID: categoryID,
    debtId: debtId,
    receivingAccountID: receivingAccountID,
    valueInDestiny: valueInDestiny,
    isHidden: isHidden,
    locLatitude: locLatitude,
    locLongitude: locLongitude,
    locAddress: locAddress,
    intervalPeriod: intervalPeriod,
    intervalEach: intervalEach,
    endDate: endDate,
    remainingTransactions: remainingTransactions,
    valueMinor: MinorUnits.fromMajor(value, scale),
    valueScale: scale,
    valueInDestinyMinor: valueInDestiny == null
        ? null
        : MinorUnits.fromMajor(valueInDestiny, targetScale),
    valueInDestinyScale: targetScale,
  );
}

AssetInDB assetRow({
  required String id,
  required String name,
  String? description,
  required String currencyId,
  required double initialValue,
  required DateTime creationDate,
  required AssetType assetType,
  String? linkedDebtId,
  int decimals = 2,
}) {
  final scale = MinorUnits.scale(decimals);
  return AssetInDB(
    id: id,
    name: name,
    description: description,
    currencyId: currencyId,
    initialValue: initialValue,
    creationDate: creationDate,
    assetType: assetType,
    linkedDebtId: linkedDebtId,
    initialValueMinor: MinorUnits.fromMajor(initialValue, scale),
    initialValueScale: scale,
  );
}

AssetValuationInDB assetValuationRow({
  required String id,
  required String assetId,
  required DateTime date,
  required double value,
  int decimals = 2,
}) {
  final scale = MinorUnits.scale(decimals);
  return AssetValuationInDB(
    id: id,
    assetId: assetId,
    date: date,
    value: value,
    valueMinor: MinorUnits.fromMajor(value, scale),
    valueScale: scale,
  );
}

AccountSnapshotInDB accountSnapshotRow({
  required String id,
  required String accountID,
  required DateTime date,
  required double cash,
  int decimals = 2,
}) {
  final scale = MinorUnits.scale(decimals);
  return AccountSnapshotInDB(
    id: id,
    accountID: accountID,
    date: date,
    cash: cash,
    cashMinor: MinorUnits.fromMajor(cash, scale),
    cashScale: scale,
  );
}

BudgetInDB budgetRow({
  required String id,
  required String name,
  required double limitAmount,
  Periodicity? intervalPeriod,
  DateTime? startDate,
  DateTime? endDate,
  required String filterID,
  int decimals = 2,
}) {
  final scale = MinorUnits.scale(decimals);
  return BudgetInDB(
    id: id,
    name: name,
    limitAmount: limitAmount,
    intervalPeriod: intervalPeriod,
    startDate: startDate,
    endDate: endDate,
    filterID: filterID,
    limitAmountMinor: MinorUnits.fromMajor(limitAmount, scale),
    limitAmountScale: scale,
  );
}

GoalInDB goalRow({
  required String id,
  required String name,
  required double amount,
  required double initialAmount,
  required DateTime startDate,
  DateTime? endDate,
  required GoalType type,
  required String filterID,
  int decimals = 2,
}) {
  final scale = MinorUnits.scale(decimals);
  return GoalInDB(
    id: id,
    name: name,
    amount: amount,
    initialAmount: initialAmount,
    startDate: startDate,
    endDate: endDate,
    type: type,
    filterID: filterID,
    amountMinor: MinorUnits.fromMajor(amount, scale),
    amountScale: scale,
    initialAmountMinor: MinorUnits.fromMajor(initialAmount, scale),
    initialAmountScale: scale,
  );
}

DebtInDB debtRow({
  required String id,
  required String name,
  required DebtDirection type,
  required String iconId,
  required String currencyId,
  required double initialAmount,
  required DateTime startDate,
  DateTime? endDate,
  int decimals = 2,
}) {
  final scale = MinorUnits.scale(decimals);
  return DebtInDB(
    id: id,
    name: name,
    type: type,
    iconId: iconId,
    currencyId: currencyId,
    initialAmount: initialAmount,
    startDate: startDate,
    endDate: endDate,
    initialAmountMinor: MinorUnits.fromMajor(initialAmount, scale),
    initialAmountScale: scale,
  );
}
