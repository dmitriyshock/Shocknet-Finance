import 'package:monekin/core/models/imports/draft.dart';

/// Reconciles alternative representations of one Gmail receipt. Keep the
/// strongest original file hash and never assemble a new fiscal identity
/// from fields found in different documents.
class ReceiptEvidence {
  static const maxParts = 9;

  static bool _uncertain(FinanceDraft d) => d.needsReview || d.ambiguousTotal;

  static int _rank(FinanceDraft d) =>
      (_uncertain(d) ? 0 : 16) +
      (d.fiscal ? 8 : 0) +
      (d.items.isNotEmpty ? 4 : 0) +
      (d.dateOnly ? 0 : 2) +
      (d.inn == null ? 0 : 1);

  static String? _method(String? method) {
    if (method == null) return null;
    final value = normalizeName(method);
    if (value.startsWith('наличн')) return 'cash';
    if (value.startsWith('безналичн') ||
        value.contains('картой') ||
        value == 'электронными' ||
        value == 'сбп') {
      return 'electronic';
    }
    return value;
  }

  static bool _matches(FinanceDraft a, FinanceDraft b) {
    if (a.kind != b.kind ||
        a.totalMinor != b.totalMinor ||
        a.currency != b.currency ||
        (a.paymentMethod != null &&
            b.paymentMethod != null &&
            _method(a.paymentMethod) != _method(b.paymentMethod)) ||
        (a.fn != null && b.fn != null && a.fn != b.fn) ||
        (a.fd != null && b.fd != null && !sameFiscalNumber(a.fd, b.fd)) ||
        (a.fp != null && b.fp != null && !sameFiscalNumber(a.fp, b.fp)) ||
        (a.inn != null && b.inn != null && a.inn != b.inn) ||
        (a.discountMinor > 0 &&
            b.discountMinor > 0 &&
            a.discountMinor != b.discountMinor) ||
        a.date.year != b.date.year ||
        a.date.month != b.date.month ||
        a.date.day != b.date.day) {
      return false;
    }
    final precise = !a.dateOnly && !b.dateOnly;
    if (precise &&
        a.date.difference(b.date).abs() > const Duration(minutes: 5)) {
      return false;
    }
    if (a.fiscal && b.fiscal) return true;
    if (!precise) return false;
    if (a.inn != null && a.inn == b.inn) return true;
    final shop = normalizeName(a.merchant);
    return shop.isNotEmpty &&
        shop != 'кассовый чек' &&
        shop == normalizeName(b.merchant);
  }

  /// Count repeated rows too. Distinct baskets can have exactly the same total.
  /// Compare raw product names, never a user correction or assigned category.
  static bool _sameBasket(List<LineItem> first, List<LineItem> second) {
    if (first.length != second.length) return false;
    Map<(String, int), List<LineItem>> groups(List<LineItem> lines) {
      final result = <(String, int), List<LineItem>>{};
      for (final l in lines) {
        (result[(normalizeName(l.name), l.totalMinor)] ??= []).add(l);
      }
      return result;
    }

    final a = groups(first);
    final b = groups(second);
    for (final group in a.entries) {
      final other = b[group.key];
      if (other == null || group.value.length != other.length) return false;
      // Missing optional data may be filled by the more detailed source.
      // Compare known quantities and unit prices as multisets, in any order.
      for (final read in <Object? Function(LineItem)>[
        (item) => item.quantityMicros,
        (item) => item.priceMinor,
        (item) => item.unit == null ? null : normalizeName(item.unit!),
        (item) => item.discountMinor == 0 ? null : item.discountMinor,
      ]) {
        final values = <Object, int>{};
        int unknown = 0;
        for (final item in group.value) {
          final v = read(item);
          if (v == null) {
            unknown++;
          } else {
            values[v] = (values[v] ?? 0) + 1;
          }
        }
        for (final item in other) {
          final v = read(item);
          if (v == null) continue;
          if ((values[v] ?? 0) > 0) {
            values[v] = values[v]! - 1;
          } else if (--unknown < 0) {
            return false;
          }
        }
      }
    }
    return true;
  }

  static int _detail(List<LineItem> lines) {
    int result = lines.length;
    for (final item in lines) {
      if (item.priceMinor != null) result++;
      if (item.quantityMicros != null) result++;
      if (item.unit != null) result++;
      if (item.discountMinor != 0) result++;
    }
    return result;
  }

  static FinanceDraft reconcile(List<FinanceDraft> parts) {
    if (parts.isEmpty) throw const FormatException('unrecognized');
    if (parts.length > maxParts) {
      throw const FormatException('multiple_receipts');
    }
    // Keep MIME preference on ties (JSON first).
    final best = parts.reduce((a, b) => _rank(b) > _rank(a) ? b : a);
    if (parts.length == 1) return best;
    // Do not join through an incomplete middle document. Every pair must
    // agree, including conflicting IDs that the highest-ranked part lacks.
    for (var i = 0; i < parts.length; i++) {
      final a = parts[i];
      if (_uncertain(a)) return best.copyWith(needsReview: true);
      for (final b in parts.skip(i + 1)) {
        if (!_matches(a, b) ||
            (a.items.isNotEmpty &&
                b.items.isNotEmpty &&
                !_sameBasket(a.items, b.items))) {
          return best.copyWith(needsReview: true);
        }
      }
    }
    var result = best;
    for (final part in parts) {
      final moreLines = _detail(part.items) > _detail(result.items);
      final morePrecise = result.dateOnly && !part.dateOnly;
      result = result.copyWith(
        date: morePrecise ? part.date : result.date,
        dateOnly: result.dateOnly && part.dateOnly,
        inn: result.inn ?? part.inn,
        paymentMethod: result.paymentMethod ?? part.paymentMethod,
        discountMinor: result.discountMinor == 0
            ? part.discountMinor
            : result.discountMinor,
        items: moreLines ? part.items : result.items,
      );
    }
    return result;
  }
}
