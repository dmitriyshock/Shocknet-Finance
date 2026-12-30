part of 'receipt_parser.dart';

/// Explicit OFD column labels take precedence over layout guesses. Columns
/// such as VAT and article number never serve as prices or quantities.
class _ReceiptColumns {
  const _ReceiptColumns._(this.columns);
  final Map<String, int> columns;

  static List<String> split(String line) =>
      line.split(RegExp(r'[\t|]')).map((e) => e.trim()).toList();

  static String? labelOf(String label) {
    final key = normalizeName(label)
        .replaceFirst(RegExp(r' (?:руб|рублей|р|rub)$'), '');
    return switch (key) {
      'название' ||
      'товар' ||
      'наименование' ||
      'наименование товара' ||
      'наименование позиции' ||
      'название товара' ||
      'товар услуга' ||
      'предмет расчета' ||
      'наименование предмета расчета' => 'name',
      'количество' || 'кол во' || 'кол' || 'колво' || 'к во' => 'quantity',
      'ед' || 'ед изм' || 'единица измерения' || 'единица' => 'unit',
      'цена' ||
      'цена за единицу' ||
      'цена за ед' ||
      'цена ед' ||
      'цена за шт' => 'price',
      'стоимость' ||
      'сумма' ||
      'итого' ||
      'всего' ||
      'сумма со скидкой' ||
      'сумма с ндс' ||
      'итоговая стоимость' ||
      'сумма позиции' => 'total',
      'скидка' || 'сумма скидки' => 'discount',
      _ => null,
    };
  }

  static _ReceiptColumns? header(List<String> cells) {
    if (cells.length < 2 || cells.length > 16) return null;
    final indexes = <String, int>{};
    for (final (i, label) in cells.indexed) {
      final field = labelOf(label);
      if (field == null) continue;
      if (indexes.containsKey(field)) return null;
      indexes[field] = i;
    }
    return indexes.containsKey('name') && indexes.containsKey('total')
        ? _ReceiptColumns._(indexes)
        : null;
  }

  static final _quantity = RegExp(
    '^(${ReceiptParser._qty})'
    r'\s*'
    '${ReceiptParser._unit}'
    r'$',
    caseSensitive: false,
  );
  LineItem? item(List<String> cells) {
    String value(String key) {
      final at = columns[key];
      return at == null || at >= cells.length ? '' : cells[at];
    }

    final name = value('name').replaceAll(RegExp(r'\s+'), ' ');
    final sum = ReceiptParser._onlyPrice.firstMatch(value('total'));
    if (sum == null ||
        name.isEmpty ||
        !RegExp('[a-zа-яё]', caseSensitive: false).hasMatch(name)) {
      return null;
    }
    var number = value('quantity');
    var price = value('price');
    // Occasionally a price and a quantity column are interchanged on a
    // single row. An explicit unit is a better signal than the header there.
    if (_quantity.firstMatch(price)?[2] != null &&
        ReceiptParser._onlyPrice.hasMatch(number)) {
      (price, number) = (number, price);
    }
    final qty = _quantity.firstMatch(number);
    final perUnit = ReceiptParser._onlyPrice.firstMatch(price);
    final unit = value('unit');
    final discount = value('discount').replaceFirst(RegExp(r'^[−-]\s*'), '');
    if ((number.isNotEmpty && qty == null) ||
        (price.isNotEmpty && perUnit == null) ||
        (discount.isNotEmpty && !ReceiptParser._onlyPrice.hasMatch(discount)) ||
        unit.length > 24 ||
        unit.isNotEmpty &&
            qty?[2] != null &&
            normalizeName(unit) != normalizeName(qty![2]!)) {
      return null;
    }
    return LineItem(
      name: name,
      totalMinor: MinorUnits.parse(sum[1]!),
      quantityMicros: qty == null ? null : MinorUnits.parse(qty[1]!, digits: 6),
      priceMinor: perUnit == null ? null : MinorUnits.parse(perUnit[1]!),
      unit: qty?[2] ?? (unit.isEmpty ? null : unit),
      discountMinor: discount.isEmpty ? 0 : MinorUnits.parse(discount),
    );
  }
}
