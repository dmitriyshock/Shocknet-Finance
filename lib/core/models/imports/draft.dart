import 'dart:convert';

import 'package:copy_with_extension/copy_with_extension.dart';
import 'package:crypto/crypto.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:monekin/core/database/utils/minor_units.dart';

part 'draft.g.dart';

enum FlowKind { expense, income, transfer, refund }

enum DraftSource {
  manual,
  file,
  shared,
  camera,
  qr,
  gmail,
  bank,
  voice,
  assistant,
  structured,
}

String normalizeName(String text) => text
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAll(RegExp(r'[^а-яa-z0-9]+'), ' ')
    .trim();

/// Document and receipt sign numbers are decimal values. OFD printouts
/// can pad them with leading zeros that JSON removes. Keep the hardware FN
/// literal and preserve the original document strings in the database.
String fiscalNumber(String field) =>
    field.replaceFirst(RegExp(r'^0+(?=\d)'), '');
bool sameFiscalNumber(String? first, String? second) =>
    first != null &&
    second != null &&
    fiscalNumber(first) == fiscalNumber(second);

String digestBytes(List<int> data) => sha256.convert(data).toString();
String fingerprint(String type, Iterable<String> parts) =>
    '$type:${digestBytes(utf8.encode(jsonEncode(parts.toList())))}';

@JsonSerializable()
@CopyWith()
class LineItem {
  const LineItem({
    required this.name,
    required this.totalMinor,
    this.quantityMicros,
    this.unit,
    this.priceMinor,
    this.discountMinor = 0,
    this.categoryId,
    this.normalizedName,
  });
  final String name;
  final String? normalizedName, unit, categoryId;
  final int totalMinor, discountMinor;
  final int? quantityMicros, priceMinor;
  String get normalized => normalizeName(normalizedName ?? name);

  /// Derive a check value only. A receipt's printed line total always remains
  /// the source of truth after an explicit user confirmation.
  int? get expectedMinor {
    final price = priceMinor, qty = quantityMicros;
    if (price == null || qty == null) return null;
    try {
      final result = MinorUnits.ratio(price, qty, 1000000);
      if (result > MinorUnits.max) return null;
      return result - discountMinor;
    } on FormatException {
      return null;
    }
  }

  bool get inconsistentPrice {
    if (priceMinor == null || quantityMicros == null) return false;
    final expected = expectedMinor;
    return expected == null ||
        expected < 0 ||
        (expected - totalMinor).abs() > 1;
  }

  void validate() {
    if (name.trim().isEmpty ||
        name.length > 512 ||
        (unit?.length ?? 0) > 24 ||
        normalized.isEmpty ||
        normalized.length > 512 ||
        totalMinor < 0 ||
        totalMinor > MinorUnits.max ||
        discountMinor < 0 ||
        discountMinor > MinorUnits.max ||
        (quantityMicros != null &&
            (quantityMicros! <= 0 || quantityMicros! > MinorUnits.max)) ||
        (priceMinor != null &&
            (priceMinor! < 0 || priceMinor! > MinorUnits.max))) {
      throw const FormatException('item');
    }
  }

  factory LineItem.fromJson(Map<String, dynamic> json) =>
      _$LineItemFromJson(json);
  Map<String, dynamic> toJson() => _$LineItemToJson(this);
}

@JsonSerializable()
class Payment {
  const Payment(this.accountId, this.amountMinor);
  final String accountId;
  final int amountMinor;
  factory Payment.fromJson(Map<String, dynamic> json) =>
      _$PaymentFromJson(json);
  Map<String, dynamic> toJson() => _$PaymentToJson(this);
}

/// Only parsed fields, never a message body or attachment. Positive amounts carry
/// an explicit semantic direction, including returns that reverse an expense.
@CopyWith()
@JsonSerializable(explicitToJson: true)
class FinanceDraft {
  const FinanceDraft({
    required this.merchant,
    required this.totalMinor,
    required this.date,
    required this.source,
    this.kind = FlowKind.expense,
    this.items = const [],
    this.receipt = false,
    this.inn,
    this.fn,
    this.fd,
    this.fp,
    this.discountMinor = 0,
    this.paymentMethod,
    this.bankId,
    this.fileHash,
    this.gmailAccount,
    this.messageId,
    this.categoryId,
    this.accountId,
    this.destinationId,
    this.payments = const [],
    this.refundOf,
    this.oneOff = false,
    this.subscription = false,
    this.currency = 'RUB',
    this.notes,
    this.dateOnly = false,
    this.needsReview = false,
  });
  final String merchant, currency;
  final int totalMinor, discountMinor;
  final DateTime date;
  final DraftSource source;
  final FlowKind kind;
  final String? inn,
      fn,
      fd,
      fp,
      paymentMethod,
      bankId,
      fileHash,
      gmailAccount,
      messageId;
  final String? categoryId, accountId, destinationId, refundOf, notes;
  final List<LineItem> items;
  final List<Payment> payments;
  final bool receipt, oneOff, subscription, dateOnly, needsReview;
  bool get fiscal => [fn, fd, fp].every((v) => v != null && v.isNotEmpty);
  bool get hasReceipt => receipt || items.isNotEmpty || fiscal;
  int get itemTotal => MinorUnits.sum(items.map((item) => item.totalMinor));
  int get discrepancy => items.isEmpty ? 0 : itemTotal - totalMinor;
  bool get ambiguousTotal =>
      discrepancy.abs() > 1 &&
      (discountMinor == 0 || discrepancy != discountMinor);
  bool get inconsistentItems => items.any((i) => i.inconsistentPrice);
  bool get requiresAmountCheck => ambiguousTotal || inconsistentItems;
  int get signedMinor => kind == FlowKind.expense ? -totalMinor : totalMinor;

  List<String> claims(String account) => [
    if (fiscal)
      fingerprint('fiscal', [fn!, fiscalNumber(fd!), fiscalNumber(fp!)]),
    if (messageId != null && gmailAccount != null)
      fingerprint('gmail', [gmailAccount!, messageId!]),
    if (bankId != null) fingerprint('bank', [account, bankId!]),
    if (fileHash != null) fingerprint('file', [fileHash!]),
  ];

  void validate({bool confirmed = false}) {
    if (totalMinor < 1 ||
        totalMinor > MinorUnits.max ||
        discountMinor < 0 ||
        discountMinor > MinorUnits.max ||
        currency != 'RUB' ||
        merchant.trim().isEmpty ||
        merchant.length > 300 ||
        (notes?.length ?? 0) > 1000 ||
        items.length > 1000 ||
        date.year < 1900 ||
        date.year > 2100 ||
        (paymentMethod?.length ?? 0) > 100 ||
        (bankId?.length ?? 0) > 200 ||
        (bankId != null && bankId!.trim().isEmpty) ||
        (inn != null && !RegExp(r'^\d{10}(?:\d{2})?$').hasMatch(inn!)) ||
        [
          fn,
          fd,
          fp,
        ].any((v) => v != null && !RegExp(r'^\d{1,24}$').hasMatch(v)) ||
        (fileHash != null && !RegExp(r'^[a-f0-9]{64}$').hasMatch(fileHash!)) ||
        (messageId == null) != (gmailAccount == null)) {
      throw const FormatException('draft');
    }
    if (kind == FlowKind.transfer &&
        (destinationId == null ||
            destinationId == accountId ||
            hasReceipt ||
            payments.isNotEmpty)) {
      throw const FormatException('transfer');
    }
    if (payments.isNotEmpty &&
        (!hasReceipt ||
            payments.length > 12 ||
            payments.map((p) => p.accountId).toSet().length !=
                payments.length ||
            payments.any((p) => p.amountMinor <= 0) ||
            MinorUnits.sum(payments.map((p) => p.amountMinor)) != totalMinor)) {
      throw const FormatException('payments');
    }
    for (final item in items) {
      item.validate();
    }
    if (items.isNotEmpty && itemTotal == 0) {
      throw const FormatException('item_total');
    }
    if (!confirmed && (requiresAmountCheck || needsReview)) {
      throw const FormatException('review');
    }
  }

  factory FinanceDraft.fromJson(Map<String, dynamic> json) =>
      _$FinanceDraftFromJson(json);
  Map<String, dynamic> toJson() => _$FinanceDraftToJson(this);
}
