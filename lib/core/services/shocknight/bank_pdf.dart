part of 'bank_reader.dart';

/// Parse local PdfRenderer / OCR text conservatively. Only signed transactions
/// can enter the review table. Page balances must never become payments.
abstract final class _BankPdf {
  static final _dates = RegExp(
    r'(?:^|\n)[ \t]*(\d\d[./]\d\d[./]\d{4})(?:\s+(\d\d:\d\d(?::\d\d)?))?',
  );
  static final _secondDate = RegExp(
    r'^\d\d[./]\d\d[./]\d{4}(?:\s+\d\d:\d\d(?::\d\d)?)?(?:\s+|$)',
  );
  static final _money = RegExp(
    r'(?:(?<![а-яa-z])(?:руб\.?|rub|rur|₽)\s*)?'
    r'(?<![\d.,+−–—-])([+−–—-]\s*\d{1,3}(?:[ \t]?\d{3})*[.,]\d{2})(?!\d|[.,]\d)'
    r'(?:\s*(\p{Sc}|руб(?:лей|ля|ль)?\.?|[a-z]{3}(?![a-z])))?',
    caseSensitive: false,
    unicode: true,
  );
  // A currency may also be printed in front of the signed value, or on
  // its own line. Never turn forex operations into ruble movements.
  static final _foreign = RegExp(
    r'(?!₽)\p{Sc}|(?<![a-z])(?:usd|eur|cny|kzt|kgs|byn|amd|gel|try|gbp|chf|azn|uah|jpy|uzs|aed)(?![a-z])|'
    r'(?<![a-z])(?!(?:rub|rur))[a-z]{3}\s*(?=[+−–—-]\s*\d)',
    unicode: true,
    caseSensitive: false,
  );
  static final _extraAmount = RegExp(
    r'\d+[.,]\d{2,}(?=\s|$|\p{Sc}|р\.|руб|ru[br])|\d+\s*(?:₽|руб\.?|р\.|ru[br]\b)',
    caseSensitive: false,
    unicode: true,
  );
  static final _notPosted = RegExp(
    r'(?:^|[^а-яёa-z])(?:отклонен[ао]?|отказано|отменен[ао]?|не проведен[ао]?|не выполнен[ао]?|'
    r'неуспешн(?:ая|о)|в обработке|на удержании|ожидает подтверждения|ошибка проведения|'
    r'declined|failed|pending|cancell?ed)(?![а-яёa-z])',
    caseSensitive: false,
  );
  static final _footer = RegExp(
    r'\n[ \t]*(?:итого\s+(?:поступлений|списаний|зачислений|за период)|остаток на (?:конец|начало)|'
    r'всего операций|конечный остаток|страница\s+\d+)',
    caseSensitive: false,
  );
  static final _suffix = RegExp(
    r'(?:^|\s+)((?:(?:карта|карты|по карте)\s*)?(?:[•∗*xх]\s*){1,12})?(\d{4})\s*$',
    caseSensitive: false,
  );

  static StatementTable read(String text, String hash) {
    if (text.length > 1000000) throw const FormatException('bank_pdf');
    final starts = _dates.allMatches(text).take(20001).toList();
    if (starts.isEmpty || starts.length > 20000) {
      throw const FormatException('bank_pdf');
    }
    final old = _legacyNumbers(text, starts);
    final intro = text
        .substring(0, starts.first.start)
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ');
    final twoDates =
        RegExp(r'дата(?: и время)? (?:совершения )?операции').hasMatch(intro) &&
        RegExp(r'дата(?: и время)? (?:списания|обработки|платежа|проводки)')
            .hasMatch(intro);
    final cardColumn = RegExp('номер карты|последние 4 цифры карты')
        .hasMatch(intro);
    final tbank =
        RegExp(r'т[-‐‑–— ]?банк|тинькофф|t-?bank|tinkoff').hasMatch(intro) &&
        (twoDates || intro.contains('сумма платежа'));
    final table = <List<String>>[
      [
        'Дата операции',
        tbank ? 'Сумма платежа' : 'Сумма',
        'Описание',
        tbank ? 'Валюта платежа' : 'Валюта',
        'Номер карты',
      ],
    ];
    final ids = <int>[0];
    final exclusions = <SkipReason, int>{};
    for (int i = 0; i < starts.length; i++) {
      final start = starts[i];
      String block(int at) => text
          .substring(
            starts[at].end,
            at + 1 < starts.length ? starts[at + 1].start : text.length,
          )
          .trim();
      var raw = block(i);
      if (raw.isEmpty && i + 1 < starts.length) {
        // A posting date on the next line is common in T-Bank. Never borrow
        // the next day's transaction to fill a missing generic statement row.
        final next = starts[i + 1];
        if (twoDates ||
            (start[1] == next[1] && start[2] != null && next[2] != null)) {
          raw = block(++i);
        }
      }
      final stop = _footer.firstMatch(raw);
      if (stop != null) raw = raw.substring(0, stop.start);
      final ({String amount, String name, String card}) parsed;
      try {
        parsed = _payment(raw, cardColumn);
      } on SkipReason catch (reason) {
        exclusions.update(reason, (n) => n + 1, ifAbsent: () => 1);
        continue;
      }
      table.add([
        '${start[1]} ${start[2] ?? ''}'.trim(),
        parsed.amount,
        parsed.name,
        'RUB',
        parsed.card,
      ]);
      // Negative source positions are reserved for rows that had no
      // previous file identity. They cannot collide with legacy row numbers.
      ids.add(old[start.start] ?? -start.start - 1);
    }
    if (table.length < 2) throw UnreadableStatement(exclusions);
    return StatementTable(
      BankFormat.pdf,
      (title: 'PDF', rows: table, epoch1904: false),
      hash,
      0,
      exclusions: exclusions,
      originalRows: ids,
    );
  }

  static ({String amount, String name, String card}) _payment(
    String source,
    bool cardColumn,
  ) {
    if (source.isEmpty || source.length > 1500) throw SkipReason.invalid;
    final value = source.replaceFirst(_secondDate, '');
    if (_notPosted.hasMatch(
      value
          .replaceAll(RegExp(r'\s+'), ' ')
          .replaceAll('ё', 'е')
          .replaceAll('Ё', 'Е'),
    )) {
      throw SkipReason.status;
    }
    if (_foreign.hasMatch(value)) throw SkipReason.foreign;
    final tokens = _money.allMatches(value).take(3).toList();
    if (tokens.isEmpty) throw SkipReason.invalidAmount;
    if (tokens.length > 2) throw SkipReason.conflict;
    int? signed;
    for (final token in tokens) {
      final currency = token[2]?.toLowerCase().replaceAll('.', '');
      if (!const {
        null,
        '₽',
        'руб',
        'рублей',
        'рубля',
        'рубль',
        'rub',
        'rur',
      }.contains(currency)) {
        throw SkipReason.foreign;
      }
      try {
        final current = statementAmount(token[1]!);
        if (current == 0) throw SkipReason.invalidAmount;
        if (signed != null && current != signed) throw SkipReason.conflict;
        signed = current;
      } on FormatException {
        throw SkipReason.invalidAmount;
      }
    }
    var name = value
        .replaceAll(_money, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (_extraAmount.hasMatch(name)) throw SkipReason.conflict;
    String card = '';
    final suffix = _suffix.firstMatch(name);
    if (suffix != null) {
      if (cardColumn || suffix[1] != null) card = suffix[2]!;
      name = name.substring(0, suffix.start).trimRight();
    }
    if (name.isEmpty ||
        name.length > 300 ||
        !RegExp('[а-яёa-z]', caseSensitive: false).hasMatch(name)) {
      throw SkipReason.description;
    }
    return (amount: tokens.first[1]!, name: name, card: card);
  }

  /// Up to 1.0.3, the file identity was based on the number of accepted
  /// PDF rows. Reproduce only that numbering, never its financial data.
  /// A newly readable row must not inherit another payment's strong file ID.
  static Map<int, int> _legacyNumbers(String text, List<RegExpMatch> starts) {
    final amount = RegExp(
      r'([+−–—-]\s*\d{1,3}(?:[ ]?\d{3})*[.,]\d{2})(?:\s*(₽|руб\.?|RUB|EUR|USD|€|\$))?',
      caseSensitive: false,
    );
    final ids = <int, int>{};
    for (int i = 0; i < starts.length; i++) {
      final start = starts[i];
      int last = i;
      String chunk() => text
          .substring(
            starts[last].end,
            last + 1 < starts.length ? starts[last + 1].start : text.length,
          )
          .trim();
      if (last + 1 < starts.length && chunk().isEmpty) last++;
      i = last;
      final value = chunk();
      if (value.length > 1500) {
        continue;
      }
      final matches = amount.allMatches(value).toList();
      if (matches.isEmpty ||
          matches.map((m) => m[1]).toSet().length != 1 ||
          matches.any(
            (m) => ['EUR', 'USD', '€', r'$'].contains(m[2]?.toUpperCase()),
          )) {
        continue;
      }
      final name = value
          .replaceAll(amount, ' ')
          .replaceFirst(
            RegExp(r'^\s*\d\d[./]\d\d[./]\d{4}(?:\s+\d\d:\d\d(?::\d\d)?)?'),
            '',
          )
          .replaceFirst(RegExp(r'\s+\*?\d{4}\s*$'), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (name.isEmpty ||
          name.length > 300 ||
          !RegExp('[а-яёa-z]', caseSensitive: false).hasMatch(name)) {
        continue;
      }
      ids[start.start] = ids.length + 1;
    }
    return ids;
  }
}
