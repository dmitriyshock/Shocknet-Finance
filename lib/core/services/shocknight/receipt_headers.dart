part of 'receipt_parser.dart';

abstract final class _ReceiptHeaders {
  static const _aliases = {
    'Пятёрочка': [
      'пятерочка',
      'пятерочки',
      'пятерочке',
      'pyaterochka',
      'pyaterochka ru',
    ],
    'Перекрёсток': ['перекресток', 'перекрестка', 'perekrestok'],
    'Магнит': ['магнит', 'магнита', 'magnit'],
    'Лента': ['лента', 'ленты', 'lenta'],
    'Ozon': ['ozon', 'озон'],
    'Яндекс Маркет': ['яндекс маркет', 'yandex market', 'market yandex'],
    'Яндекс Еда': ['яндекс еда', 'yandex eats', 'еда яндекс'],
    'Лукойл': ['лукойл', 'lukoil'],
    'Газпромнефть': ['газпромнефть', 'azs gazprom'],
    'Роснефть': ['роснефть', 'rosneft'],
    'ВкусВилл': ['вкусвилл', 'vkusvill'],
    'Самокат': ['самокат', 'samokat'],
    'Wildberries': ['wildberries', 'вайлдберриз'],
    'Додо Пицца': ['додо пицца', 'dodo pizza'],
  };

  // A brand mentioned on a product line, in a link, or in a loyalty ad
  // is not evidence that the brand sold the receipt.
  static final _seller = RegExp(
    r'^(магазин|продавец|организация|торговая точка|название магазина|наименование (?:продавца|организации)|место расч[её]тов?)(?:[ ]*[:=|\t][ ]*(.{0,240}))?$',
    caseSensitive: false,
  );
  static final _company = RegExp(
    r'^(?:ооо|ао|пао|ип|оао|зао|азс|кафе|ресторан|кофейня|пекарня|бар)\s+.{1,190}$',
    caseSensitive: false,
  );
  static final _unreliable = RegExp(
    r'(?:https?://|www\.|@|\.(?:ru|com|рф)(?:$|[/\s])|\d[,.]\d\d(?:\D|$)|[₽\t|])',
    caseSensitive: false,
  );
  static final _brandPrefix = RegExp(
    r'^(?:(?:ваш )?(?:(?:кассовый|электронный) )?чек (?:от |из |в )?)?(?:(?:сеть )?(?:магазин|магазина|магазинов|гипермаркет|супермаркет|азс|маркетплейс|доставка|ооо|пао|оао|зао|ао) )?',
  );
  static final _brandSuffix = RegExp(r' (?:магазин |азс )?\d{1,8}$');
  static final _numberedBranch = RegExp(
    r'(?:№|#|магазин|азс)\s*\d{1,8}\s*$',
    caseSensitive: false,
  );

  static final _brands = <String, String>{
    for (final entry in _aliases.entries)
      for (final name in entry.value) name: entry.key,
  };

  static bool _looksLikeItem(List<String> lines, int index) {
    final row = lines[index];
    if (_unreliable.hasMatch(row) || ReceiptParser._date.hasMatch(row)) {
      return true;
    }
    if (index + 1 >= lines.length) return false;
    final next = lines[index + 1];
    if (const {
      'quantity',
      'price',
    }.contains(_ReceiptBlocks._field(next)?.key)) {
      return true;
    }
    if (_ReceiptBlocks._times.hasMatch(next) &&
        (ReceiptParser._calculation.hasMatch(next) ||
            ReceiptParser._reversed.hasMatch(next))) {
      return true;
    }
    return false;
  }

  static String? merchant(List<String> lines) {
    String? place;
    for (final (i, line) in lines.indexed) {
      final label = _seller.firstMatch(line);
      if (label == null) continue;
      var name = (label[2] ?? '').trim();
      if (name.isEmpty) {
        if (i + 1 == lines.length ||
            _looksLikeItem(lines, i + 1) ||
            ReceiptParser._metadata.hasMatch(lines[i + 1])) {
          continue;
        }
        name = lines[i + 1];
      }
      if (name.length < 2 ||
          name.length > 240 ||
          _unreliable.hasMatch(name) ||
          !RegExp('[a-zа-яё]', caseSensitive: false).hasMatch(name)) {
        continue;
      }
      if (label[1]!.toLowerCase().startsWith('место')) {
        place ??= ReceiptParser._field(name);
      } else {
        return ReceiptParser._field(name);
      }
    }
    for (final (i, line) in lines.indexed) {
      if (ReceiptParser._total.hasMatch(line) ||
          ReceiptParser._totalHeader.hasMatch(line) ||
          _ReceiptColumns.header(_ReceiptColumns.split(line)) != null) {
        break;
      }
      if (_looksLikeItem(lines, i)) continue;
      final normalized = normalizeName(line);
      final name = normalized.replaceFirst(_brandPrefix, '');
      final key = _numberedBranch.hasMatch(line)
          ? name.replaceFirst(_brandSuffix, '')
          : name;
      final brand = _brands[normalized] ?? _brands[key];
      if (brand != null) return brand;
      if (_company.hasMatch(line)) return ReceiptParser._field(line);
    }
    return place;
  }

  // Search for a fiscal timestamp across receipt templates. A date printed
  // next to an order, delivery or promotion never displaces a payment date.
  static final _numericYear = RegExp(r'^\d{1,2}[./-]\d{1,2}[./-]\d{2}$');
  static final _digit = RegExp(r'\d');
  static final _stamp = RegExp(
    r'(?:^|[^\d./])((?:19|20)\d\d-\d\d-\d\d|\d{1,2}[./-]\d{1,2}[./-](?:20\d\d|19\d\d|\d\d))(?!\d)'
    r'(?:(?:[T ,\t|]+(?:в\s+)?|[\s,|;]+время(?: расч[её]та)?\s*[:=]?\s*)(\d{1,2}:\d\d(?::\d\d)?)(?:\.\d{1,6})?(Z|[+-]\d\d:?\d\d)?)?',
    caseSensitive: false,
  );
  static final _explicitDate = RegExp(
    r'(?:^| )(?:дата(?: и время)? (?:расчета|расчетов|платежа|покупки|продажи|операции|оплаты(?: заказа)?|чека|формирования (?:кассового )?чека|фискального документа|выдачи (?:кассового )?чека|проведения операции|совершения расчета|осуществления расчета)|время и дата расчета|чек(?: \d+)? от|оплачено|время расчета|покупка от|дата возврата)$',
  );
  static final _otherDate = RegExp(
    r'(?:^| )(?:заказ|заказа|оформлен|доставк[аи]|самовывоз|срок|до|скидк[аи]|акци[яи]|отправлен|изготовлен|годен|бонусы|регистрация|регистрации|артикул|арт|гарантия|начисление|реклама)(?: |$)',
  );
  static final _plainLabel = RegExp(
    r'^(?:дата|дата и время|время и дата|дата время|чек|кассовый чек|электронный чек)(?: \d+)?$',
  );
  static final _nextTime = RegExp(
    r'^(?:время(?: (?:покупки|чека|расч[её]та|оплаты|операции))?\s*[:=\t|]?\s*|в\s+)?(\d{1,2}:\d\d(?::\d\d)?)(?:\s*(?:\(?мск\)?|по местному времени))?$',
    caseSensitive: false,
  );
  static final _timeLabel = RegExp(
    r'^время(?: (?:покупки|чека|расчета|оплаты|операции))?$',
  );
  static String? _timeAfter(List<String> lines, int i) {
    if (i + 1 >= lines.length) return null;
    final next = lines[i + 1];
    if (_timeLabel.hasMatch(normalizeName(next)) && i + 2 < lines.length) {
      return _nextTime.firstMatch(lines[i + 2])?[1];
    }
    return _nextTime.firstMatch(next)?[1];
  }

  static ({DateTime date, bool dateOnly, bool review}) moment(
    List<String> lines,
    DateTime? received,
  ) {
    DateTime? found;
    var precision = 0, priority = 0;
    var conflict = false;
    for (final (index, raw) in lines.indexed) {
      if (raw.contains('://') || !_digit.hasMatch(raw)) continue;
      final line = ReceiptParser._numericDates(raw).trim();
      for (final match in _stamp.allMatches(line)) {
        final day = match[1]!;
        final position = match.start + (match[0]!.startsWith(day) ? 0 : 1);
        var label = normalizeName(line.substring(0, position));
        if (label.isEmpty && index > 0) {
          final prior = normalizeName(lines[index - 1]);
          if (_explicitDate.hasMatch(prior) ||
              _plainLabel.hasMatch(prior) ||
              _otherDate.hasMatch(prior) && !_digit.hasMatch(prior)) {
            label = prior;
          }
        }
        final fiscal = _explicitDate.hasMatch(label);
        if (!fiscal && _otherDate.hasMatch(label)) continue;
        final labeled = fiscal || _plainLabel.hasMatch(label);
        final clock =
            match[2] ??
            (line.substring(match.end).trim().isEmpty &&
                    (labeled || label.isEmpty)
                ? _timeAfter(lines, index)
                : null);
        if (!labeled && clock == null && _numericYear.hasMatch(day)) continue;
        final zone = match[3]?.toUpperCase();
        if (zone != null && zone != 'Z') {
          final offset = zone.substring(1).replaceAll(':', '');
          final h = int.parse(offset.substring(0, 2)),
              m = int.parse(offset.substring(2));
          if (h > 14 || m >= 60 || h == 14 && m != 0) {
            throw const FormatException('date');
          }
        }
        final rank = fiscal
            ? 3
            : labeled || label.isEmpty
            ? 2
            : 1;
        if (rank < priority) continue;
        final value = documentDate(
          clock == null ? day : '$day $clock${zone ?? ''}',
        );
        final exact = clock == null
            ? 0
            : clock.split(':').length == 3
            ? 2
            : 1;
        if (found != null && rank == priority) {
          if (found.year != value.year ||
              found.month != value.month ||
              found.day != value.day ||
              precision > 0 &&
                  exact > 0 &&
                  (found.hour != value.hour || found.minute != value.minute) ||
              precision == 2 && exact == 2 && found.second != value.second) {
            conflict = true;
            continue;
          }
          if (exact <= precision) continue;
        } else {
          conflict = false;
        }
        found = value;
        precision = exact;
        priority = rank;
      }
    }
    if (found == null && received == null) throw const FormatException('date');
    return (
      date: found ?? received!,
      dateOnly: precision == 0,
      review: conflict || priority < 2,
    );
  }
}
