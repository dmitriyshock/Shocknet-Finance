import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/receipt_evidence.dart';

void main() {
  LineItem line({int? n, int? price, String? unit, int discount = 0}) =>
      LineItem(
        name: 'Молоко',
        totalMinor: 10000,
        quantityMicros: n == null ? null : n * 1000000,
        priceMinor: price,
        unit: unit,
        discountMinor: discount,
      );
  final base = FinanceDraft(
    merchant: 'Магнит',
    totalMinor: 20000,
    date: DateTime(2026, 1, 7, 10),
    fn: '1234567890123456',
    fd: '00007',
    fp: '00062',
    receipt: true,
    source: DraftSource.gmail,
  );
  FinanceDraft receipt(List<LineItem> items) =>
      base.copyWith(totalMinor: items.length * 10000, items: items);
  bool ok(List<LineItem> a, List<LineItem> b) =>
      !ReceiptEvidence.reconcile([receipt(a), receipt(b)]).needsReview;

  test('equal totals and independent column multisets are insufficient when row pairs conflict', () {
    final first = [
      line(n: 1, price: 10000, unit: 'шт'),
      line(n: 2, price: 5000, unit: 'л'),
    ];
    final swapped = [
      line(n: 1, price: 5000, unit: 'л'),
      line(n: 2, price: 10000, unit: 'шт'),
    ];
    expect(ok(first, swapped), isFalse);
    expect(ok(swapped.reversed.toList(), first), isFalse);
    expect(ok(first, [line(n: 1, unit: 'л'), line(n: 2, unit: 'шт')]), isFalse);
    expect(ok(first, first.reversed.toList()), isTrue);
    final discounts = [line(n: 1, discount: 50), line(n: 2, discount: 10)];
    expect(
      ok(discounts, [line(n: 1, discount: 10), line(n: 2, discount: 50)]),
      isFalse,
    );
  });
  test('rows missing only optional details are matched once even if the first possible assignment is wrong', () {
    final detailed = [
      line(n: 2, price: 5000),
      line(n: 1, price: 10000),
      line(n: 3, price: 3333),
    ];
    final sparse = [line(), line(price: 5000), line(n: 1)];
    expect(ok(detailed, sparse), isTrue);
    expect(ok(sparse, detailed), isTrue);
    final reconciled = ReceiptEvidence.reconcile([
      receipt(sparse),
      receipt(detailed),
    ]);
    expect(reconciled.items.map((e) => e.priceMinor), [5000, 10000, 3333]);
    expect(ok(detailed, [line(n: 2), line(price: 5000), line()]), isFalse);
    expect(ok([line(n: 2), line(price: 5000), line()], detailed), isFalse);
  });

  test(
    'all two-row permutations agree with independent exhaustive pairing',
    () {
      final choices = [
        line(),
        line(n: 1),
        line(n: 2),
        line(price: 5000),
        line(price: 10000),
        line(n: 1, price: 10000),
        line(n: 2, price: 5000),
      ];
      bool pair(LineItem a, LineItem b) =>
          (a.quantityMicros == null ||
              b.quantityMicros == null ||
              a.quantityMicros == b.quantityMicros) &&
          (a.priceMinor == null ||
              b.priceMinor == null ||
              a.priceMinor == b.priceMinor);
      var cases = 0;
      for (final a in choices) {
        for (final b in choices) {
          for (final c in choices) {
            for (final d in choices) {
              expect(
                ok([a, b], [c, d]),
                pair(a, c) && pair(b, d) || pair(a, d) && pair(b, c),
              );
              cases++;
            }
          }
        }
      }
      expect(cases, 2401);
    },
  );

  test('large repeated baskets scale predictably and ambiguous groups require review', () {
    final bulk = List.generate(1000, (i) => line(n: i + 1));
    expect(ok(bulk, bulk.reversed.toList()), isTrue);
    expect(ok(bulk, List.filled(1000, line())), isTrue);
    expect(ok(bulk, [...bulk.take(999), line()]), isFalse);
    expect(
      () => ReceiptEvidence.reconcile(
        List.filled(ReceiptEvidence.maxParts + 1, base),
      ),
      throwsFormatException,
    );
  });

  test('complementary fiscal fragments can never create an invented strong identity', () {
    final combined = ReceiptEvidence.reconcile([
      base.copyWith(fn: null),
      base.copyWith(fd: null, fp: null),
    ]);
    expect(combined.fiscal, isFalse);
    expect(
      combined.claims('sf-card').where((key) => key.startsWith('fiscal:')),
      isEmpty,
    );
    final conflict = ReceiptEvidence.reconcile([
      base,
      base.copyWith(fd: '7', fp: '62'),
      base.copyWith(fp: '63'),
    ]);
    expect(conflict.needsReview, isTrue);
  });
}
