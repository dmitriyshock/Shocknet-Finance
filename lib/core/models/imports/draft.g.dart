// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'draft.dart';

// **************************************************************************
// CopyWithGenerator
// **************************************************************************

abstract class _$LineItemCWProxy {
  LineItem name(String name);

  LineItem totalMinor(int totalMinor);

  LineItem quantityMicros(int? quantityMicros);

  LineItem unit(String? unit);

  LineItem priceMinor(int? priceMinor);

  LineItem discountMinor(int discountMinor);

  LineItem categoryId(String? categoryId);

  LineItem normalizedName(String? normalizedName);

  /// Creates a new instance with the provided field values.
  /// Omitted fields keep their values; explicit `null` clears nullable fields.
  /// The public API rejects `null` for non-nullable fields. To update a single field use `LineItem(...).copyWith.fieldName(value)`.
  ///
  /// Example:
  /// ```dart
  /// LineItem(...).copyWith(id: 12, name: "My name")
  /// ```
  LineItem call({
    String name,
    int totalMinor,
    int? quantityMicros,
    String? unit,
    int? priceMinor,
    int discountMinor,
    String? categoryId,
    String? normalizedName,
  });
}

/// Callable proxy for `copyWith` functionality.
/// Use as `instanceOfLineItem.copyWith(...)` or call `instanceOfLineItem.copyWith.fieldName(value)` for a single field.
class _$LineItemCWProxyImpl implements _$LineItemCWProxy {
  const _$LineItemCWProxyImpl(this._value);

  final LineItem _value;

  @override
  LineItem name(String name) => call(name: name);

  @override
  LineItem totalMinor(int totalMinor) => call(totalMinor: totalMinor);

  @override
  LineItem quantityMicros(int? quantityMicros) =>
      call(quantityMicros: quantityMicros);

  @override
  LineItem unit(String? unit) => call(unit: unit);

  @override
  LineItem priceMinor(int? priceMinor) => call(priceMinor: priceMinor);

  @override
  LineItem discountMinor(int discountMinor) =>
      call(discountMinor: discountMinor);

  @override
  LineItem categoryId(String? categoryId) => call(categoryId: categoryId);

  @override
  LineItem normalizedName(String? normalizedName) =>
      call(normalizedName: normalizedName);

  /// Creates a new instance with the provided field values.
  /// Omitted fields keep their values; explicit `null` clears nullable fields.
  /// The public API rejects `null` for non-nullable fields. To update a single field use `LineItem(...).copyWith.fieldName(value)`.
  ///
  /// Example:
  /// ```dart
  /// LineItem(...).copyWith(id: 12, name: "My name")
  /// ```
  @override
  LineItem call({
    Object? name = const $CopyWithPlaceholder(),
    Object? totalMinor = const $CopyWithPlaceholder(),
    Object? quantityMicros = const $CopyWithPlaceholder(),
    Object? unit = const $CopyWithPlaceholder(),
    Object? priceMinor = const $CopyWithPlaceholder(),
    Object? discountMinor = const $CopyWithPlaceholder(),
    Object? categoryId = const $CopyWithPlaceholder(),
    Object? normalizedName = const $CopyWithPlaceholder(),
  }) {
    return LineItem(
      name: name == const $CopyWithPlaceholder() || name == null
          ? _value.name
          // ignore: cast_nullable_to_non_nullable
          : name as String,
      totalMinor:
          totalMinor == const $CopyWithPlaceholder() || totalMinor == null
          ? _value.totalMinor
          // ignore: cast_nullable_to_non_nullable
          : totalMinor as int,
      quantityMicros: quantityMicros == const $CopyWithPlaceholder()
          ? _value.quantityMicros
          // ignore: cast_nullable_to_non_nullable
          : quantityMicros as int?,
      unit: unit == const $CopyWithPlaceholder()
          ? _value.unit
          // ignore: cast_nullable_to_non_nullable
          : unit as String?,
      priceMinor: priceMinor == const $CopyWithPlaceholder()
          ? _value.priceMinor
          // ignore: cast_nullable_to_non_nullable
          : priceMinor as int?,
      discountMinor:
          discountMinor == const $CopyWithPlaceholder() || discountMinor == null
          ? _value.discountMinor
          // ignore: cast_nullable_to_non_nullable
          : discountMinor as int,
      categoryId: categoryId == const $CopyWithPlaceholder()
          ? _value.categoryId
          // ignore: cast_nullable_to_non_nullable
          : categoryId as String?,
      normalizedName: normalizedName == const $CopyWithPlaceholder()
          ? _value.normalizedName
          // ignore: cast_nullable_to_non_nullable
          : normalizedName as String?,
    );
  }
}

extension $LineItemCopyWith on LineItem {
  /// Returns a callable class used to build a new instance with modified fields.
  /// Example: `instanceOfLineItem.copyWith(...)` or `instanceOfLineItem.copyWith.fieldName(...)`.
  // ignore: library_private_types_in_public_api
  _$LineItemCWProxy get copyWith => _$LineItemCWProxyImpl(this);

  /// Returns a copy of the object with the selected fields set to `null`.
  /// A flag set to `false` leaves the field unchanged. Prefer `copyWith(field: null)` or `copyWith.fieldName(null)` for single-field updates.
  ///
  /// Example:
  /// ```dart
  /// LineItem(...).copyWithNull(firstField: true, secondField: true)
  /// ```
  LineItem copyWithNull({
    bool quantityMicros = false,
    bool unit = false,
    bool priceMinor = false,
    bool categoryId = false,
    bool normalizedName = false,
  }) {
    return LineItem(
      name: name,
      totalMinor: totalMinor,
      quantityMicros: quantityMicros == true ? null : this.quantityMicros,
      unit: unit == true ? null : this.unit,
      priceMinor: priceMinor == true ? null : this.priceMinor,
      discountMinor: discountMinor,
      categoryId: categoryId == true ? null : this.categoryId,
      normalizedName: normalizedName == true ? null : this.normalizedName,
    );
  }
}

abstract class _$FinanceDraftCWProxy {
  FinanceDraft merchant(String merchant);

  FinanceDraft totalMinor(int totalMinor);

  FinanceDraft date(DateTime date);

  FinanceDraft source(DraftSource source);

  FinanceDraft kind(FlowKind kind);

  FinanceDraft items(List<LineItem> items);

  FinanceDraft receipt(bool receipt);

  FinanceDraft inn(String? inn);

  FinanceDraft fn(String? fn);

  FinanceDraft fd(String? fd);

  FinanceDraft fp(String? fp);

  FinanceDraft discountMinor(int discountMinor);

  FinanceDraft paymentMethod(String? paymentMethod);

  FinanceDraft bankId(String? bankId);

  FinanceDraft fileHash(String? fileHash);

  FinanceDraft gmailAccount(String? gmailAccount);

  FinanceDraft messageId(String? messageId);

  FinanceDraft categoryId(String? categoryId);

  FinanceDraft accountId(String? accountId);

  FinanceDraft destinationId(String? destinationId);

  FinanceDraft payments(List<Payment> payments);

  FinanceDraft refundOf(String? refundOf);

  FinanceDraft oneOff(bool oneOff);

  FinanceDraft subscription(bool subscription);

  FinanceDraft currency(String currency);

  FinanceDraft notes(String? notes);

  FinanceDraft dateOnly(bool dateOnly);

  FinanceDraft needsReview(bool needsReview);

  /// Creates a new instance with the provided field values.
  /// Omitted fields keep their values; explicit `null` clears nullable fields.
  /// The public API rejects `null` for non-nullable fields. To update a single field use `FinanceDraft(...).copyWith.fieldName(value)`.
  ///
  /// Example:
  /// ```dart
  /// FinanceDraft(...).copyWith(id: 12, name: "My name")
  /// ```
  FinanceDraft call({
    String merchant,
    int totalMinor,
    DateTime date,
    DraftSource source,
    FlowKind kind,
    List<LineItem> items,
    bool receipt,
    String? inn,
    String? fn,
    String? fd,
    String? fp,
    int discountMinor,
    String? paymentMethod,
    String? bankId,
    String? fileHash,
    String? gmailAccount,
    String? messageId,
    String? categoryId,
    String? accountId,
    String? destinationId,
    List<Payment> payments,
    String? refundOf,
    bool oneOff,
    bool subscription,
    String currency,
    String? notes,
    bool dateOnly,
    bool needsReview,
  });
}

/// Callable proxy for `copyWith` functionality.
/// Use as `instanceOfFinanceDraft.copyWith(...)` or call `instanceOfFinanceDraft.copyWith.fieldName(value)` for a single field.
class _$FinanceDraftCWProxyImpl implements _$FinanceDraftCWProxy {
  const _$FinanceDraftCWProxyImpl(this._value);

  final FinanceDraft _value;

  @override
  FinanceDraft merchant(String merchant) => call(merchant: merchant);

  @override
  FinanceDraft totalMinor(int totalMinor) => call(totalMinor: totalMinor);

  @override
  FinanceDraft date(DateTime date) => call(date: date);

  @override
  FinanceDraft source(DraftSource source) => call(source: source);

  @override
  FinanceDraft kind(FlowKind kind) => call(kind: kind);

  @override
  FinanceDraft items(List<LineItem> items) => call(items: items);

  @override
  FinanceDraft receipt(bool receipt) => call(receipt: receipt);

  @override
  FinanceDraft inn(String? inn) => call(inn: inn);

  @override
  FinanceDraft fn(String? fn) => call(fn: fn);

  @override
  FinanceDraft fd(String? fd) => call(fd: fd);

  @override
  FinanceDraft fp(String? fp) => call(fp: fp);

  @override
  FinanceDraft discountMinor(int discountMinor) =>
      call(discountMinor: discountMinor);

  @override
  FinanceDraft paymentMethod(String? paymentMethod) =>
      call(paymentMethod: paymentMethod);

  @override
  FinanceDraft bankId(String? bankId) => call(bankId: bankId);

  @override
  FinanceDraft fileHash(String? fileHash) => call(fileHash: fileHash);

  @override
  FinanceDraft gmailAccount(String? gmailAccount) =>
      call(gmailAccount: gmailAccount);

  @override
  FinanceDraft messageId(String? messageId) => call(messageId: messageId);

  @override
  FinanceDraft categoryId(String? categoryId) => call(categoryId: categoryId);

  @override
  FinanceDraft accountId(String? accountId) => call(accountId: accountId);

  @override
  FinanceDraft destinationId(String? destinationId) =>
      call(destinationId: destinationId);

  @override
  FinanceDraft payments(List<Payment> payments) => call(payments: payments);

  @override
  FinanceDraft refundOf(String? refundOf) => call(refundOf: refundOf);

  @override
  FinanceDraft oneOff(bool oneOff) => call(oneOff: oneOff);

  @override
  FinanceDraft subscription(bool subscription) =>
      call(subscription: subscription);

  @override
  FinanceDraft currency(String currency) => call(currency: currency);

  @override
  FinanceDraft notes(String? notes) => call(notes: notes);

  @override
  FinanceDraft dateOnly(bool dateOnly) => call(dateOnly: dateOnly);

  @override
  FinanceDraft needsReview(bool needsReview) => call(needsReview: needsReview);

  /// Creates a new instance with the provided field values.
  /// Omitted fields keep their values; explicit `null` clears nullable fields.
  /// The public API rejects `null` for non-nullable fields. To update a single field use `FinanceDraft(...).copyWith.fieldName(value)`.
  ///
  /// Example:
  /// ```dart
  /// FinanceDraft(...).copyWith(id: 12, name: "My name")
  /// ```
  @override
  FinanceDraft call({
    Object? merchant = const $CopyWithPlaceholder(),
    Object? totalMinor = const $CopyWithPlaceholder(),
    Object? date = const $CopyWithPlaceholder(),
    Object? source = const $CopyWithPlaceholder(),
    Object? kind = const $CopyWithPlaceholder(),
    Object? items = const $CopyWithPlaceholder(),
    Object? receipt = const $CopyWithPlaceholder(),
    Object? inn = const $CopyWithPlaceholder(),
    Object? fn = const $CopyWithPlaceholder(),
    Object? fd = const $CopyWithPlaceholder(),
    Object? fp = const $CopyWithPlaceholder(),
    Object? discountMinor = const $CopyWithPlaceholder(),
    Object? paymentMethod = const $CopyWithPlaceholder(),
    Object? bankId = const $CopyWithPlaceholder(),
    Object? fileHash = const $CopyWithPlaceholder(),
    Object? gmailAccount = const $CopyWithPlaceholder(),
    Object? messageId = const $CopyWithPlaceholder(),
    Object? categoryId = const $CopyWithPlaceholder(),
    Object? accountId = const $CopyWithPlaceholder(),
    Object? destinationId = const $CopyWithPlaceholder(),
    Object? payments = const $CopyWithPlaceholder(),
    Object? refundOf = const $CopyWithPlaceholder(),
    Object? oneOff = const $CopyWithPlaceholder(),
    Object? subscription = const $CopyWithPlaceholder(),
    Object? currency = const $CopyWithPlaceholder(),
    Object? notes = const $CopyWithPlaceholder(),
    Object? dateOnly = const $CopyWithPlaceholder(),
    Object? needsReview = const $CopyWithPlaceholder(),
  }) {
    return FinanceDraft(
      merchant: merchant == const $CopyWithPlaceholder() || merchant == null
          ? _value.merchant
          // ignore: cast_nullable_to_non_nullable
          : merchant as String,
      totalMinor:
          totalMinor == const $CopyWithPlaceholder() || totalMinor == null
          ? _value.totalMinor
          // ignore: cast_nullable_to_non_nullable
          : totalMinor as int,
      date: date == const $CopyWithPlaceholder() || date == null
          ? _value.date
          // ignore: cast_nullable_to_non_nullable
          : date as DateTime,
      source: source == const $CopyWithPlaceholder() || source == null
          ? _value.source
          // ignore: cast_nullable_to_non_nullable
          : source as DraftSource,
      kind: kind == const $CopyWithPlaceholder() || kind == null
          ? _value.kind
          // ignore: cast_nullable_to_non_nullable
          : kind as FlowKind,
      items: items == const $CopyWithPlaceholder() || items == null
          ? _value.items
          // ignore: cast_nullable_to_non_nullable
          : items as List<LineItem>,
      receipt: receipt == const $CopyWithPlaceholder() || receipt == null
          ? _value.receipt
          // ignore: cast_nullable_to_non_nullable
          : receipt as bool,
      inn: inn == const $CopyWithPlaceholder()
          ? _value.inn
          // ignore: cast_nullable_to_non_nullable
          : inn as String?,
      fn: fn == const $CopyWithPlaceholder()
          ? _value.fn
          // ignore: cast_nullable_to_non_nullable
          : fn as String?,
      fd: fd == const $CopyWithPlaceholder()
          ? _value.fd
          // ignore: cast_nullable_to_non_nullable
          : fd as String?,
      fp: fp == const $CopyWithPlaceholder()
          ? _value.fp
          // ignore: cast_nullable_to_non_nullable
          : fp as String?,
      discountMinor:
          discountMinor == const $CopyWithPlaceholder() || discountMinor == null
          ? _value.discountMinor
          // ignore: cast_nullable_to_non_nullable
          : discountMinor as int,
      paymentMethod: paymentMethod == const $CopyWithPlaceholder()
          ? _value.paymentMethod
          // ignore: cast_nullable_to_non_nullable
          : paymentMethod as String?,
      bankId: bankId == const $CopyWithPlaceholder()
          ? _value.bankId
          // ignore: cast_nullable_to_non_nullable
          : bankId as String?,
      fileHash: fileHash == const $CopyWithPlaceholder()
          ? _value.fileHash
          // ignore: cast_nullable_to_non_nullable
          : fileHash as String?,
      gmailAccount: gmailAccount == const $CopyWithPlaceholder()
          ? _value.gmailAccount
          // ignore: cast_nullable_to_non_nullable
          : gmailAccount as String?,
      messageId: messageId == const $CopyWithPlaceholder()
          ? _value.messageId
          // ignore: cast_nullable_to_non_nullable
          : messageId as String?,
      categoryId: categoryId == const $CopyWithPlaceholder()
          ? _value.categoryId
          // ignore: cast_nullable_to_non_nullable
          : categoryId as String?,
      accountId: accountId == const $CopyWithPlaceholder()
          ? _value.accountId
          // ignore: cast_nullable_to_non_nullable
          : accountId as String?,
      destinationId: destinationId == const $CopyWithPlaceholder()
          ? _value.destinationId
          // ignore: cast_nullable_to_non_nullable
          : destinationId as String?,
      payments: payments == const $CopyWithPlaceholder() || payments == null
          ? _value.payments
          // ignore: cast_nullable_to_non_nullable
          : payments as List<Payment>,
      refundOf: refundOf == const $CopyWithPlaceholder()
          ? _value.refundOf
          // ignore: cast_nullable_to_non_nullable
          : refundOf as String?,
      oneOff: oneOff == const $CopyWithPlaceholder() || oneOff == null
          ? _value.oneOff
          // ignore: cast_nullable_to_non_nullable
          : oneOff as bool,
      subscription:
          subscription == const $CopyWithPlaceholder() || subscription == null
          ? _value.subscription
          // ignore: cast_nullable_to_non_nullable
          : subscription as bool,
      currency: currency == const $CopyWithPlaceholder() || currency == null
          ? _value.currency
          // ignore: cast_nullable_to_non_nullable
          : currency as String,
      notes: notes == const $CopyWithPlaceholder()
          ? _value.notes
          // ignore: cast_nullable_to_non_nullable
          : notes as String?,
      dateOnly: dateOnly == const $CopyWithPlaceholder() || dateOnly == null
          ? _value.dateOnly
          // ignore: cast_nullable_to_non_nullable
          : dateOnly as bool,
      needsReview:
          needsReview == const $CopyWithPlaceholder() || needsReview == null
          ? _value.needsReview
          // ignore: cast_nullable_to_non_nullable
          : needsReview as bool,
    );
  }
}

extension $FinanceDraftCopyWith on FinanceDraft {
  /// Returns a callable class used to build a new instance with modified fields.
  /// Example: `instanceOfFinanceDraft.copyWith(...)` or `instanceOfFinanceDraft.copyWith.fieldName(...)`.
  // ignore: library_private_types_in_public_api
  _$FinanceDraftCWProxy get copyWith => _$FinanceDraftCWProxyImpl(this);

  /// Returns a copy of the object with the selected fields set to `null`.
  /// A flag set to `false` leaves the field unchanged. Prefer `copyWith(field: null)` or `copyWith.fieldName(null)` for single-field updates.
  ///
  /// Example:
  /// ```dart
  /// FinanceDraft(...).copyWithNull(firstField: true, secondField: true)
  /// ```
  FinanceDraft copyWithNull({
    bool inn = false,
    bool fn = false,
    bool fd = false,
    bool fp = false,
    bool paymentMethod = false,
    bool bankId = false,
    bool fileHash = false,
    bool gmailAccount = false,
    bool messageId = false,
    bool categoryId = false,
    bool accountId = false,
    bool destinationId = false,
    bool refundOf = false,
    bool notes = false,
  }) {
    return FinanceDraft(
      merchant: merchant,
      totalMinor: totalMinor,
      date: date,
      source: source,
      kind: kind,
      items: items,
      receipt: receipt,
      inn: inn == true ? null : this.inn,
      fn: fn == true ? null : this.fn,
      fd: fd == true ? null : this.fd,
      fp: fp == true ? null : this.fp,
      discountMinor: discountMinor,
      paymentMethod: paymentMethod == true ? null : this.paymentMethod,
      bankId: bankId == true ? null : this.bankId,
      fileHash: fileHash == true ? null : this.fileHash,
      gmailAccount: gmailAccount == true ? null : this.gmailAccount,
      messageId: messageId == true ? null : this.messageId,
      categoryId: categoryId == true ? null : this.categoryId,
      accountId: accountId == true ? null : this.accountId,
      destinationId: destinationId == true ? null : this.destinationId,
      payments: payments,
      refundOf: refundOf == true ? null : this.refundOf,
      oneOff: oneOff,
      subscription: subscription,
      currency: currency,
      notes: notes == true ? null : this.notes,
      dateOnly: dateOnly,
      needsReview: needsReview,
    );
  }
}

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

LineItem _$LineItemFromJson(Map<String, dynamic> json) => LineItem(
  name: json['name'] as String,
  totalMinor: (json['totalMinor'] as num).toInt(),
  quantityMicros: (json['quantityMicros'] as num?)?.toInt(),
  unit: json['unit'] as String?,
  priceMinor: (json['priceMinor'] as num?)?.toInt(),
  discountMinor: (json['discountMinor'] as num?)?.toInt() ?? 0,
  categoryId: json['categoryId'] as String?,
  normalizedName: json['normalizedName'] as String?,
);

Map<String, dynamic> _$LineItemToJson(LineItem instance) => <String, dynamic>{
  'name': instance.name,
  'normalizedName': instance.normalizedName,
  'unit': instance.unit,
  'categoryId': instance.categoryId,
  'totalMinor': instance.totalMinor,
  'discountMinor': instance.discountMinor,
  'quantityMicros': instance.quantityMicros,
  'priceMinor': instance.priceMinor,
};

Payment _$PaymentFromJson(Map<String, dynamic> json) =>
    Payment(json['accountId'] as String, (json['amountMinor'] as num).toInt());

Map<String, dynamic> _$PaymentToJson(Payment instance) => <String, dynamic>{
  'accountId': instance.accountId,
  'amountMinor': instance.amountMinor,
};

FinanceDraft _$FinanceDraftFromJson(Map<String, dynamic> json) => FinanceDraft(
  merchant: json['merchant'] as String,
  totalMinor: (json['totalMinor'] as num).toInt(),
  date: DateTime.parse(json['date'] as String),
  source: $enumDecode(_$DraftSourceEnumMap, json['source']),
  kind:
      $enumDecodeNullable(_$FlowKindEnumMap, json['kind']) ?? FlowKind.expense,
  items:
      (json['items'] as List<dynamic>?)
          ?.map((e) => LineItem.fromJson(e as Map<String, dynamic>))
          .toList() ??
      const [],
  receipt: json['receipt'] as bool? ?? false,
  inn: json['inn'] as String?,
  fn: json['fn'] as String?,
  fd: json['fd'] as String?,
  fp: json['fp'] as String?,
  discountMinor: (json['discountMinor'] as num?)?.toInt() ?? 0,
  paymentMethod: json['paymentMethod'] as String?,
  bankId: json['bankId'] as String?,
  fileHash: json['fileHash'] as String?,
  gmailAccount: json['gmailAccount'] as String?,
  messageId: json['messageId'] as String?,
  categoryId: json['categoryId'] as String?,
  accountId: json['accountId'] as String?,
  destinationId: json['destinationId'] as String?,
  payments:
      (json['payments'] as List<dynamic>?)
          ?.map((e) => Payment.fromJson(e as Map<String, dynamic>))
          .toList() ??
      const [],
  refundOf: json['refundOf'] as String?,
  oneOff: json['oneOff'] as bool? ?? false,
  subscription: json['subscription'] as bool? ?? false,
  currency: json['currency'] as String? ?? 'RUB',
  notes: json['notes'] as String?,
  dateOnly: json['dateOnly'] as bool? ?? false,
  needsReview: json['needsReview'] as bool? ?? false,
);

Map<String, dynamic> _$FinanceDraftToJson(FinanceDraft instance) =>
    <String, dynamic>{
      'merchant': instance.merchant,
      'currency': instance.currency,
      'totalMinor': instance.totalMinor,
      'discountMinor': instance.discountMinor,
      'date': instance.date.toIso8601String(),
      'source': _$DraftSourceEnumMap[instance.source]!,
      'kind': _$FlowKindEnumMap[instance.kind]!,
      'inn': instance.inn,
      'fn': instance.fn,
      'fd': instance.fd,
      'fp': instance.fp,
      'paymentMethod': instance.paymentMethod,
      'bankId': instance.bankId,
      'fileHash': instance.fileHash,
      'gmailAccount': instance.gmailAccount,
      'messageId': instance.messageId,
      'categoryId': instance.categoryId,
      'accountId': instance.accountId,
      'destinationId': instance.destinationId,
      'refundOf': instance.refundOf,
      'notes': instance.notes,
      'items': instance.items.map((e) => e.toJson()).toList(),
      'payments': instance.payments.map((e) => e.toJson()).toList(),
      'receipt': instance.receipt,
      'oneOff': instance.oneOff,
      'subscription': instance.subscription,
      'dateOnly': instance.dateOnly,
      'needsReview': instance.needsReview,
    };

const _$DraftSourceEnumMap = {
  DraftSource.manual: 'manual',
  DraftSource.file: 'file',
  DraftSource.shared: 'shared',
  DraftSource.camera: 'camera',
  DraftSource.qr: 'qr',
  DraftSource.gmail: 'gmail',
  DraftSource.bank: 'bank',
  DraftSource.voice: 'voice',
  DraftSource.assistant: 'assistant',
  DraftSource.structured: 'structured',
};

const _$FlowKindEnumMap = {
  FlowKind.expense: 'expense',
  FlowKind.income: 'income',
  FlowKind.transfer: 'transfer',
  FlowKind.refund: 'refund',
};
