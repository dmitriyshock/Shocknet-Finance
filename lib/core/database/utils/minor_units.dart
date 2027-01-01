/// Integer boundaries for the ledger, imports and reports. Decimal text is
/// converted directly, without passing monetary strings through binary floats.
abstract final class MinorUnits {
  static const scales = [
    1,
    10,
    100,
    1000,
    10000,
    100000,
    1000000,
    10000000,
    100000000,
  ];
  static const max = 9007199254740991;

  static int scale(int digits) {
    if (digits < 0 || digits >= scales.length) {
      throw const FormatException('precision');
    }
    return scales[digits];
  }

  /// Do not join pieces of malformed amounts. Spaces in pasted numbers
  /// are only allowed between complete thousands groups or after the sign.
  static final _group = RegExp(r'[ \u00a0\u2007\u202f]');
  static final _numeric = RegExp(
    r'^[+-]?(?:\d+|\d{1,3}(?:[ \u00a0\u2007\u202f]\d{3})+)(?:[.,]\d+)?$',
  );
  static final _rub = RegExp(
    r'(?:₽|руб\.?|р\.?|RUB|RUR)$',
    caseSensitive: false,
  );

  static String normalizedNumber(String source, {bool rubles = false}) {
    if (source.length > 100) throw const FormatException('length');
    var text = source.trim().replaceAll('−', '-');
    if (rubles) text = text.replaceFirst(_rub, '').trimRight();
    text = text.replaceFirstMapped(
      RegExp(r'^([+-])[ \u00a0\u2007\u202f]+'),
      (match) => match[1]!,
    );
    if (!_numeric.hasMatch(text)) throw const FormatException('amount');
    return text.replaceAll(_group, '').replaceAll(',', '.');
  }

  static int parse(String source, {int digits = 2, bool round = false}) {
    final normalized = normalizedNumber(source, rubles: true);
    final match = RegExp(r'^([+-]?)(\d{1,16})(?:\.(\d{1,16}))?$')
        .firstMatch(normalized);
    if (match == null) throw const FormatException('amount');
    final factor = scale(digits);
    final units = int.parse(match[2]!);
    if (units > max ~/ factor) throw const FormatException('overflow');
    final decimals = (match[3] ?? '').padRight(digits, '0');
    final tail = decimals.substring(digits);
    if (!round && tail.contains(RegExp('[1-9]'))) {
      throw const FormatException('precision');
    }
    final value =
        units * factor +
        (digits == 0 ? 0 : int.parse(decimals.substring(0, digits))) +
        (tail.isNotEmpty && tail.codeUnitAt(0) >= 53 ? 1 : 0);
    if (value > max) throw const FormatException('overflow');
    return match[1] == '-' ? -value : value;
  }

  /// Legacy Flutter forms produce doubles. Only convert once on input.
  static int fromMajor(double value, int factor) {
    if (!value.isFinite || value.abs() > max / factor) {
      throw const FormatException('amount');
    }
    final digits = scales.indexOf(factor);
    final text = value.toString();
    if (text.contains('e')) return (value * factor).round();
    return parse(text, digits: digits, round: true);
  }

  static String decimal(int value, {int digits = 2, String separator = '.'}) {
    final factor = scale(digits);
    final amount = value.abs();
    final whole = amount ~/ factor;
    final fraction = digits == 0
        ? ''
        : '$separator${(amount % factor).toString().padLeft(digits, '0')}';
    return '${value < 0 ? '-' : ''}$whole$fraction';
  }

  static String rub(int value, {bool trim = true}) {
    final parts = decimal(value.abs(), separator: ',').split(',');
    final grouped = parts.first.replaceAllMapped(
      RegExp(r'\d(?=(\d{3})+$)'),
      (m) => '${m[0]}\u202f',
    );
    final fraction = trim && parts.last == '00' ? '' : ',${parts.last}';
    return '${value < 0 ? '−' : ''}$grouped$fraction\u00a0₽';
  }

  static int ratio(int amount, int numerator, int denominator) {
    if (denominator <= 0) throw const FormatException('denominator');
    final n = BigInt.from(amount) * BigInt.from(numerator);
    final d = BigInt.from(denominator);
    final result = (n.abs() + d ~/ BigInt.two) ~/ d;
    if (!result.isValidInt) throw const FormatException('overflow');
    return n.isNegative ? -result.toInt() : result.toInt();
  }

  static int sum(Iterable<int> amounts) {
    var total = 0;
    for (final a in amounts) {
      if (a > max || a < -max || (total + a).abs() > max) {
        throw const FormatException('overflow');
      }
      total += a;
    }
    return total;
  }

  /// Distributes a known total by largest remainder, preserving the last kopeck.
  static List<int> allocate(int total, List<int> weights) {
    if (total < 0 || weights.any((v) => v < 0)) {
      throw const FormatException('weight');
    }
    final sumWeights = sum(weights);
    if (sumWeights == 0) {
      if (total != 0) throw const FormatException('weight');
      return List.filled(weights.length, 0);
    }
    final divisor = BigInt.from(sumWeights);
    final raw = weights
        .map((w) => BigInt.from(w) * BigInt.from(total))
        .toList();
    final result = raw.map((v) => (v ~/ divisor).toInt()).toList();
    final order = List.generate(raw.length, (i) => i)
      ..sort((a, b) {
        final cmp = (raw[b] % divisor).compareTo(raw[a] % divisor);
        return cmp == 0 ? a.compareTo(b) : cmp;
      });
    final extra = total - sum(result);
    for (final i in order.take(extra)) {
      result[i]++;
    }
    return result;
  }
}
