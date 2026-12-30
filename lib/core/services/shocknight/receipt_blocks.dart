part of 'receipt_parser.dart';

/// Items printed vertically are common in mobile HTML and PDF text layers.
/// Consume only explicitly labelled fields. A terminal receipt total cannot
/// complete a broken product, and discounts here belong to their own line.
class _ReceiptBlocks {
  final items = <int, LineItem>{};
  final consumed = <int>{};
  bool incomplete = false;
  static final _separator = RegExp(r'[:=|\t]');
  static final _number = RegExp(r'^№?\s*\d{1,4}[.)]\s+');
  static final _times = RegExp(
    r'\d[^=]{0,12}[xх×✕*]\s*\d',
    caseSensitive: false,
  );
  static final _extra = RegExp(
    r'^(?:(?:ставка\s+)?ндс|артикул|штрих[- ]?код)\s*[:=|\t]?\s*[\d.,%а-яa-z-]+(?:\s*₽)?$',
    caseSensitive: false,
  );
  static final _equals = RegExp(r'^\s*=\s*');

  _ReceiptBlocks(List<String> lines, String? merchant) {
    final stop = lines.indexWhere(
      (s) =>
          ReceiptParser._total.hasMatch(s) ||
          ReceiptParser._totalHeader.hasMatch(s),
    );
    if (stop <= 0) return;
    for (int i = 0; i < stop; i++) {
      if (consumed.contains(i)) continue;
      final line = lines[i];
      if (line.contains('://') || ReceiptParser._date.hasMatch(line)) continue;
      if (_times.hasMatch(line) &&
          i + 1 < stop &&
          _calculation(lines, i, merchant)) {
        continue;
      }

      final first = _field(line);
      final explicit = first?.key == 'name';
      String name;
      int next = i + 1;
      if (explicit) {
        name = first!.value;
        if (name.isEmpty) {
          if (next >= stop || _field(lines[next]) != null) continue;
          name = lines[next++];
        }
      } else {
        if (first != null ||
            next >= stop ||
            line.contains(_separator) ||
            !const {'quantity', 'price'}.contains(_field(lines[next])?.key)) {
          continue;
        }
        name = line;
      }
      final numbered = _number.hasMatch(name);
      name = name.replaceFirst(_number, '').trim();
      if (!_isName(name, merchant)) continue;
      final values = <String, String>{'name': name};
      bool invalid = false;
      while (next < stop && next - i < 20) {
        final field = _field(lines[next]);
        if (field == null && _extra.hasMatch(lines[next])) {
          next++;
          continue;
        }
        if (field == null || field.key == 'name') break;
        // A discount after a line total can be the discount on the whole
        // receipt. Only take an unambiguously positioned line discount.
        if (field.key == 'discount' && values.containsKey('total')) break;
        next++;
        String value = field.value;
        if (value.isEmpty &&
            next < stop &&
            _field(lines[next]) == null &&
            !_extra.hasMatch(lines[next]) &&
            !_number.hasMatch(lines[next])) {
          value = lines[next++];
        }
        if (value.isEmpty || values.containsKey(field.key)) invalid = true;
        values[field.key] = value;
      }
      if (!values.containsKey('price') && !values.containsKey('quantity')) {
        continue;
      }
      if (!numbered &&
          !explicit &&
          !(values.containsKey('price') && values.containsKey('quantity'))) {
        continue;
      }
      // Use exactly the same unit, precision and printed-price checks as a
      // horizontal table. No arithmetic is used to infer missing fields.
      final columns = _ReceiptColumns._({
        for (final (index, key) in values.keys.indexed) key: index,
      });
      LineItem? item;
      if (!invalid) {
        try {
          item = columns.item(values.values.toList());
          item?.validate();
        } on FormatException {
          item = null;
        }
      }
      if (item == null) {
        incomplete = true;
      } else {
        items[i] = item;
      }
      for (int n = i; n < next; n++) {
        consumed.add(n);
      }
    }
  }

  static bool _isName(String name, String? merchant) =>
      name.length >= 2 &&
      name.length <= 512 &&
      !name.contains('://') &&
      !ReceiptParser._metadata.hasMatch(name) &&
      !ReceiptParser._date.hasMatch(name) &&
      RegExp('[а-яёa-z]', caseSensitive: false).hasMatch(name) &&
      (merchant == null || normalizeName(name) != normalizeName(merchant));

  static ({String key, String value})? _field(String line) {
    final pos = line.indexOf(_separator);
    if ((pos < 0 ? line.length : pos) > 48) return null;
    final label = pos < 0 ? line : line.substring(0, pos);
    final key = _ReceiptColumns.labelOf(label);
    if (key == null ||
        ReceiptParser._totalHeader.hasMatch(label) ||
        normalizeName(label) == 'всего') {
      return null;
    }
    final value = pos < 0 ? '' : line.substring(pos + 1).trim();
    if (value.contains(RegExp(r'[\t|]'))) return null;
    return (key: key, value: value);
  }

  bool _calculation(List<String> lines, int i, String? merchant) {
    final line = lines[i];
    final amount = lines[i + 1].replaceFirst(_equals, '');
    if (!ReceiptParser._onlyPrice.hasMatch(amount) ||
        ReceiptParser._metadata.hasMatch(line) ||
        ReceiptParser._calculation.hasMatch(line) ||
        ReceiptParser._reversed.hasMatch(line)) {
      return false;
    }
    final joined = '$line = $amount';
    final match =
        ReceiptParser._calculation.firstMatch(joined) ??
        ReceiptParser._reversed.firstMatch(joined);
    if (match == null) return false;
    final above = match[1]!.trim().isEmpty;
    if (above &&
        (i == 0 ||
            consumed.contains(i - 1) ||
            !_isName(lines[i - 1], merchant) ||
            ReceiptParser._simple.hasMatch(lines[i - 1]))) {
      return false;
    }
    final item = ReceiptParser._product(
      joined,
      above ? lines[i - 1] : null,
      null,
    );
    if (item == null) return false;
    if (above) consumed.add(i - 1);
    consumed.addAll([i, i + 1]);
    items[i] = item;
    return true;
  }
}
