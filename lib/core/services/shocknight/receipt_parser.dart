import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:monekin/core/database/utils/minor_units.dart';
import 'package:monekin/core/models/imports/draft.dart';

part 'receipt_blocks.dart';
part 'receipt_columns.dart';

String cleanText(String value, {bool markControls = false}) => value
    .replaceAll(
      RegExp(
        r'[\x00-\x08\x0B\x0C\x0E-\x1F\u200B-\u200F\u202A-\u202E\u2066-\u2069\ufeff]',
      ),
      markControls ? '\ufffd' : '',
    )
    .replaceAll(RegExp(r'[\u00A0\u202F]'), ' ')
    .replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .trim();

DateTime checkedDate(
  int year,
  int month,
  int day, [
  int h = 0,
  int m = 0,
  int s = 0,
]) {
  final v = DateTime(year, month, day, h, m, s);
  if (year < 1900 ||
      year > 2100 ||
      v.year != year ||
      v.month != month ||
      v.day != day ||
      v.hour != h ||
      v.minute != m ||
      v.second != s) {
    throw const FormatException('date');
  }
  return v;
}

/// Russia's day-first notation, ISO, QR timestamps and Unix time.
DateTime documentDate(Object? value) {
  if (value is int && value >= 0 && value < 4200000000000) {
    final parsed = DateTime.fromMillisecondsSinceEpoch(
      value < 10000000000 ? value * 1000 : value,
    );
    if (parsed.year < 1900 || parsed.year > 2100) {
      throw const FormatException('date');
    }
    return parsed;
  }
  if (value is! String || value.length > 60) {
    throw const FormatException('date');
  }
  final s = cleanText(value).replaceAll(RegExp(r'\s+'), ' ');
  final ru = RegExp(
    r'^(\d{1,2})[./-](\d{1,2})[./-](\d{2}|\d{4})(?:[T ,]+(\d{1,2}):(\d{2})(?::(\d{2}))?)?$',
  ).firstMatch(s);
  final iso = RegExp(
    r'^(\d{4})-?(\d\d)-?(\d\d)(?:[T ](\d\d):?(\d\d)(?::?(\d\d))?(?:\.\d{1,6})?(Z|[+-]\d\d:?\d\d)?)?$',
  ).firstMatch(s);
  final match = ru ?? iso;
  if (match == null) throw const FormatException('date');
  int part(int index) => int.parse(match[index] ?? '0');
  final y = part(ru != null ? 3 : 1);
  final result = checkedDate(
    y < 100 ? y + 2000 : y,
    part(2),
    part(ru != null ? 1 : 3),
    part(4),
    part(5),
    part(6),
  );
  if (iso != null && iso[7] != null) return DateTime.parse(s).toLocal();
  return result;
}

class ReceiptParser {
  const ReceiptParser();
  static const maxText = 2000000;

  static String? _field(Object? value, {int size = 300}) {
    if (value == null) return null;
    if (value is! String && value is! num) throw const FormatException('field');
    final text = cleanText(value.toString()).replaceAll(RegExp(r'\s+'), ' ');
    if (text.length > size) throw const FormatException('field');
    return text.isEmpty ? null : text;
  }

  static bool _dayOnly(Object? value) =>
      value is String &&
      !RegExp(r'[T,\s]\d{1,2}:?\d{2}').hasMatch(cleanText(value));

  static int _minor(Object? value) {
    if (value is int && value >= 0 && value <= MinorUnits.max) return value;
    if (value is String && RegExp(r'^\d{1,16}$').hasMatch(value)) {
      return _minor(int.parse(value));
    }
    throw const FormatException('kopecks');
  }

  /// Parse as inert data. No WebView, external images, scripts or stylesheet
  /// evaluation. Table cell delimiters preserve the receipt's columns.
  static String plainHtml(String content) {
    if (content.length > maxText || '<'.allMatches(content).length > 60000) {
      throw const FormatException('limit');
    }
    final root = html.parseFragment(content);
    final out = StringBuffer();
    void visit(dom.Node node, int depth, {bool inCell = false}) {
      if (depth > 70 || out.length > maxText) {
        throw const FormatException('limit');
      }
      if (node is dom.Text) {
        out.write(node.data.replaceAll(RegExp(r'\s+'), ' '));
        return;
      }
      final element = node is dom.Element ? node : null;
      final tag = element?.localName;
      if (const {
        'script',
        'style',
        'template',
        'head',
        'svg',
        'iframe',
        'object',
        'form',
        'input',
        'noscript',
        'img',
        'canvas',
        'video',
        'audio',
        'embed',
        'link',
        'meta',
        'title',
      }.contains(tag)) {
        return;
      }
      final attrs = element?.attributes;
      if (attrs != null &&
          (attrs.containsKey('hidden') ||
              attrs['aria-hidden'] == 'true' ||
              RegExp(
                r'(display\s*:\s*none|visibility\s*:\s*hidden|opacity\s*:\s*0(?:[; ]|$))',
                caseSensitive: false,
              ).hasMatch(attrs['style'] ?? ''))) {
        return;
      }
      final block = const {
        'p',
        'div',
        'li',
        'br',
        'tr',
        'h1',
        'h2',
        'h3',
        'pre',
        'section',
        'table',
        'hr',
      }.contains(tag);
      final cell = tag == 'td' || tag == 'th';
      final inline = inCell && tag != 'tr' && tag != 'table';
      final boundary = inline ? ' ' : '\n';
      if (block) out.write(boundary);
      final multi = cell && (element?.parent?.children.length ?? 0) > 1;
      for (final child in node.nodes) {
        visit(child, depth + 1, inCell: inline || multi);
      }
      if (cell) out.write('\t');
      if (block) out.write(boundary);
    }

    visit(root, 0);
    return cleanText(out.toString())
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .join('\n');
  }

  List<FinanceDraft> parse(
    String value, {
    DraftSource source = DraftSource.file,
    String? fileHash,
    DateTime? received,
    String? accountId,
    bool ocr = false,
    String? scannedQr,
  }) {
    if ((value.isEmpty && scannedQr == null) ||
        value.length > maxText ||
        (scannedQr?.length ?? 0) > 2048) {
      throw const FormatException('limit');
    }
    final raw = cleanText(value);
    if (raw.isEmpty && scannedQr == null) throw const FormatException('empty');
    final List<FinanceDraft> drafts;
    if (!ocr &&
        scannedQr == null &&
        (raw.startsWith('{') || raw.startsWith('['))) {
      drafts = _json(jsonDecode(raw), source);
    } else {
      final text =
          RegExp(
            r'<(?:html|div|table|body|tr|p|br|span|!doctype)\b',
            caseSensitive: false,
          ).hasMatch(raw)
          ? plainHtml(raw)
          : raw;
      final scans = RegExp(
        r'(?:^|[?\s])((?:t|fn|s|n|i|fp)=[0-9T.,:]+(?:&(?:t|fn|s|n|i|fp)=[0-9T.,:]+){4,6})(?=$|[\s&#])',
      ).allMatches(text).map((m) => m[1]!).toSet();
      if (scannedQr != null) {
        final start = scannedQr.indexOf('?') + 1;
        scans.add(scannedQr.substring(start));
      }
      if (scans.length > 1) throw const FormatException('multiple_qr');
      if (scans.isNotEmpty) {
        final qr = parseQr(scans.single, source: source);
        FinanceDraft? detailed;
        if (text.contains('\n')) {
          try {
            detailed = parseText(text, source: source, received: received);
          } on FormatException catch (error) {
            if (error.message == 'multiple_receipts') rethrow;
            detailed = null;
          }
        }
        drafts = [detailed == null ? qr : _combine(detailed, qr)];
      } else {
        drafts = [parseText(text, source: source, received: received)];
      }
    }
    final result = <FinanceDraft>[];
    for (final (i, d) in drafts.indexed) {
      final draft = d.copyWith(
        accountId: accountId ?? d.accountId,
        source: d.source == DraftSource.structured ? d.source : source,
        fileHash: fileHash == null
            ? null
            : drafts.length == 1
            ? fileHash
            : digestBytes(utf8.encode('$fileHash:$i')),
        needsReview: d.needsReview || ocr,
      );
      draft.validate(confirmed: true);
      result.add(draft);
    }
    return result;
  }

  /// A paper receipt can contain unrelated promotion or return codes.
  /// Only fill missing fields when the printed facts and QR agree.
  static FinanceDraft _combine(FinanceDraft d, FinanceDraft qr) {
    final dateMatches =
        d.date.year == qr.date.year &&
        d.date.month == qr.date.month &&
        d.date.day == qr.date.day &&
        (d.dateOnly ||
            (d.date.hour == qr.date.hour && d.date.minute == qr.date.minute));
    final conflict =
        !dateMatches ||
        d.totalMinor != qr.totalMinor ||
        d.kind != qr.kind ||
        (d.fn != null && d.fn != qr.fn) ||
        (d.fd != null && !sameFiscalNumber(d.fd, qr.fd)) ||
        (d.fp != null && !sameFiscalNumber(d.fp, qr.fp));
    if (conflict) return d.copyWith(needsReview: true);
    return d.copyWith(
      fn: d.fn ?? qr.fn,
      fd: d.fd ?? qr.fd,
      fp: d.fp ?? qr.fp,
      date: d.dateOnly ? qr.date : d.date,
      dateOnly: false,
    );
  }

  FinanceDraft parseQr(String raw, {DraftSource source = DraftSource.qr}) {
    if (raw.length > 2048) throw const FormatException('qr');
    final query = raw.contains('?') ? raw.substring(raw.indexOf('?') + 1) : raw;
    if (query.split('&').map((s) => s.split('=').first).toSet().length !=
        query.split('&').length) {
      throw const FormatException('qr');
    }
    if (!RegExp(r'^[0-9T.,:=&a-z]+$').hasMatch(query)) {
      throw const FormatException('qr');
    }
    final p = Uri.splitQueryString(query);
    if (![
          't',
          's',
          'fn',
          'i',
          'fp',
          'n',
        ].every((k) => p[k]?.isNotEmpty == true) ||
        !{'1', '2', '3', '4'}.contains(p['n'])) {
      throw const FormatException('qr');
    }
    final draft = FinanceDraft(
      merchant: 'Кассовый чек',
      date: documentDate(p['t']),
      totalMinor: MinorUnits.parse(p['s']!),
      kind: switch (p['n']) {
        '2' => FlowKind.refund,
        '3' => FlowKind.income,
        _ => FlowKind.expense,
      },
      fn: p['fn'],
      fd: p['i'],
      fp: p['fp'],
      source: source,
      receipt: true,
      // Standard QR data contains no merchant name or purchased lines.
      needsReview: true,
    );
    draft.validate(confirmed: true);
    return draft;
  }

  List<FinanceDraft> _json(Object? json, DraftSource source) {
    if (json is Map<String, dynamic> &&
        const {
          'shocknet.import',
          'shocknight.import',
        }.contains(json['format'])) {
      if (json['version'] != 1 || json['operations'] is! List) {
        throw const FormatException('version');
      }
      final rows = json['operations'] as List;
      if (rows.isEmpty || rows.length > 5000) {
        throw const FormatException('limit');
      }
      return [for (final row in rows) _structured(row)];
    }
    final rows = json is List ? json : [json];
    if (rows.isEmpty || rows.length > 1000) {
      throw const FormatException('limit');
    }
    return [for (final row in rows) _fiscal(row, source)];
  }

  FinanceDraft _structured(Object? row) {
    if (row is! Map<String, dynamic> || row['merchant'] is! String) {
      throw const FormatException('structure');
    }
    const allowed = {
      'merchant',
      'date',
      'totalMinor',
      'kind',
      'receipt',
      'items',
      'inn',
      'fn',
      'fd',
      'fp',
      'paymentMethod',
      'discountMinor',
      'categoryId',
      'notes',
      'currency',
      'oneOff',
      'subscription',
      'accountId',
      'destinationId',
      'payments',
      'bankId',
      'dateOnly',
    };
    if (row.keys.any((k) => !allowed.contains(k))) {
      throw const FormatException('field');
    }
    if (row['totalMinor'] is! int ||
        (row['discountMinor'] != null && row['discountMinor'] is! int)) {
      throw const FormatException('kopecks');
    }
    final payments = row['payments'] ?? [];
    if (payments is! List ||
        payments.length > 12 ||
        payments.any(
          (p) =>
              p is! Map ||
              p.length != 2 ||
              p['accountId'] is! String ||
              (p['accountId'] as String).trim().isEmpty ||
              (p['accountId'] as String).length > 128 ||
              p['amountMinor'] is! int,
        )) {
      throw const FormatException('payments');
    }
    final items = row['items'] ?? [];
    if (items is! List || items.length > 1000) {
      throw const FormatException('items');
    }
    for (final item in items) {
      if (item is! Map ||
          item['totalMinor'] is! int ||
          item['name'] is! String ||
          item.keys.any(
            (k) => !const {
              'name',
              'totalMinor',
              'categoryId',
              'priceMinor',
              'discountMinor',
              'quantityMicros',
              'unit',
              'normalizedName',
            }.contains(k),
          ) ||
          [
            'discountMinor',
            'priceMinor',
            'quantityMicros',
          ].any((k) => item[k] != null && item[k] is! int)) {
        throw const FormatException('item');
      }
    }
    try {
      return FinanceDraft.fromJson({
        ...row,
        'merchant': _field(row['merchant']),
        'date': documentDate(row['date']).toIso8601String(),
        if (_dayOnly(row['date'])) 'dateOnly': true,
        'source': 'structured',
        'needsReview': true,
      });
    } catch (_) {
      throw const FormatException('structure');
    }
  }

  FinanceDraft _fiscal(Object? data, DraftSource source) {
    if (data is! Map) throw const FormatException('document');
    Map input = data;
    for (final key in ['ticket', 'document', 'receipt']) {
      final child = input[key];
      if (child is Map) input = child;
    }
    String? identifier(List<String> aliases, {bool decimal = false}) {
      String? first;
      for (final name in aliases) {
        final next = _field(input[name]);
        if (next == null) continue;
        if (first != null &&
            !(decimal ? sameFiscalNumber(first, next) : first == next)) {
          throw const FormatException('multiple_receipts');
        }
        first ??= next;
      }
      return first;
    }

    final total = _minor(input['totalSum']);
    final received = documentDate(input['dateTime']);
    final op = input['operationType'];
    final items = input['items'] ?? [];
    if (items is! List || items.length > 1000) {
      throw const FormatException('items');
    }
    final lines = <LineItem>[];
    for (final item in items) {
      if (item is! Map) throw const FormatException('item');
      final name = _field(item['name'], size: 512);
      if (name == null) throw const FormatException('item');
      final q = item['quantity'];
      final price = item['price'];
      final sum = item['sum'];
      final measure = item['measureOfQuantity'];
      lines.add(
        LineItem(
          name: name,
          totalMinor: _minor(sum),
          priceMinor: price == null ? null : _minor(price),
          discountMinor: _minor(item['discountSum'] ?? 0),
          quantityMicros: q == null
              ? null
              : MinorUnits.parse(q.toString(), digits: 6),
          unit: _field(
            item['unit'] ??
                item['unitName'] ??
                const {
                  0: 'шт',
                  10: 'г',
                  11: 'кг',
                  12: 'т',
                  22: 'м',
                  40: 'мл',
                  41: 'л',
                }[measure],
            size: 24,
          ),
        ),
      );
    }
    final merchant = _field(input['retailPlace']) ?? _field(input['user']);
    final cash = _minor(input['cashTotalSum'] ?? 0);
    final card = _minor(input['ecashTotalSum'] ?? input['electronically'] ?? 0);
    final method = cash > 0 && card > 0
        ? 'Смешанная оплата'
        : cash > 0
        ? 'Наличные'
        : card > 0
        ? 'Безналичная оплата'
        : null;
    return FinanceDraft(
      merchant: merchant ?? 'Кассовый чек',
      totalMinor: total,
      date: received,
      dateOnly: _dayOnly(input['dateTime']),
      receipt: true,
      kind: switch (op) {
        2 => FlowKind.refund,
        3 => FlowKind.income,
        _ => FlowKind.expense,
      },
      fn: identifier(const ['fiscalDriveNumber', 'fn']),
      fd: identifier(const ['fiscalDocumentNumber', 'fd'], decimal: true),
      fp: identifier(const [
        'fiscalSign',
        'fiscalDocumentSign',
        'fp',
      ], decimal: true),
      inn: _field(input['userInn']),
      source: source,
      items: lines,
      paymentMethod: method,
      discountMinor: _minor(input['discountSum'] ?? 0),
      needsReview:
          merchant == null ||
          !{1, 2}.contains(op) ||
          lines.any((e) => e.inconsistentPrice) ||
          (input['electronically'] != null &&
              _minor(input['electronically']) != card) ||
          (cash > 0 && card > 0) ||
          (cash + card > 0 && cash + card != total),
    );
  }

  static const _money =
      r'(?:\d{1,3}(?:[ ]\d{3}){1,4}|\d{1,15})(?:[,.]\d{1,2})?';
  static const _currency = r'(?:₽|руб\.?|р\.?|rub)?';
  static const _qty = r'\d{1,10}(?:[,.]\d{1,6})?';
  static const _unit = r'(шт\.?|кг|г|мл|л|метр|м|уп\.?|ед\.?|порц\.?)?';
  static final _date = RegExp(
    r'(?:^|\D)(\d{1,2}[./-]\d{1,2}[./-](?:20\d\d|19\d\d|\d\d(?=[T ,]+\d{1,2}:\d\d))|(?:20\d\d|19\d\d)-\d\d-\d\d)(?:[T ,]+(\d{1,2}:\d\d(?::\d\d)?))?(?:$|\D)',
  );
  static const _months = [
    'января',
    'февраля',
    'марта',
    'апреля',
    'мая',
    'июня',
    'июля',
    'августа',
    'сентября',
    'октября',
    'ноября',
    'декабря',
  ];
  static final _writtenDate = RegExp(
    r'(?:^|[^\d])(\d{1,2}) +([а-яё]{3,8}) +((?:19|20)\d\d)(?: +г(?:ода|\.)?)?(?: +в)?(?=$|[ ,\n])',
    caseSensitive: false,
  );
  static String _numericDates(String input) =>
      input.replaceAllMapped(_writtenDate, (match) {
        final month = _months.indexOf(match[2]!.toLowerCase()) + 1;
        if (month == 0) return match[0]!;
        return ' ${match[1]}.$month.${match[3]}';
      });

  static final _total = RegExp(
    '^(?:итого(?:вая сумма| к оплате| с уч[её]том скид[оки]*)?|итог(?: чека)?|к оплате|сумма (?:по чеку|чека)|всего(?: к оплате)?|сумма расч[её]та|полная стоимость|оплачено)'
    r'\s*(?:\(\s*руб\.?\s*\)|₽)?\s*[:=—-]?\s*('
    '$_money'
    r')\s*'
    '$_currency'
    r'\s*$',
    caseSensitive: false,
  );
  static final _totalHeader = RegExp(
    r'^(итог[о]?|итоговая сумма|к оплате|сумма (?:по чеку|чека)|всего к оплате)\s*[:=]?\s*$',
    caseSensitive: false,
  );
  static final _onlyPrice = RegExp(
    r'^(' + _money + r')\s*' + _currency + r'$',
    caseSensitive: false,
  );
  static final _discount = RegExp(
    r'^(?:скидка|сумма скидки|скидка по чеку|общая скидка)\s*[:=-]?\s*[-−]?(' +
        _money +
        r')\s*' +
        _currency +
        r'$',
    caseSensitive: false,
  );
  static final _calculation = RegExp(
    r'^(.{0,460}?)\s*(' +
        _qty +
        r')\s*' +
        _unit +
        r'\s*[xх×✕*]\s*(' +
        _money +
        r')\s*' +
        _currency +
        r'\s*(?:=|—|\s)\s*(' +
        _money +
        r')\s*' +
        _currency +
        r'$',
    caseSensitive: false,
  );
  static final _reversed = RegExp(
    r'^(.{0,460}?)\s*(' +
        _money +
        r')\s*' +
        _currency +
        r'\s*[xх×✕*]\s*(' +
        _qty +
        r')\s*' +
        _unit +
        r'\s*=\s*(' +
        _money +
        r')\s*' +
        _currency +
        r'$',
    caseSensitive: false,
  );
  static final _simple = RegExp(
    r'^(.{2,440}?)(?:\t+|\.{2,}| {2,}|\s*=\s*|\s+)((?:\d{1,3}(?: \d{3}){1,3}|\d{1,12})[.,]\d\d)\s*' +
        _currency +
        r'$',
    caseSensitive: false,
  );
  static final _metadata = RegExp(
    r'^(?:кассов|электронн(?:ый чек|ыми|ая оплата|ые средства)|дата|признак|адрес|кассир|телефон|сайт|инн|фп|фд|фн|ндс|в т\.?\s*ч|в том числе|нало[гч]|безнал|сумм|всего|позици|стоимость|итог|оплат|получено|сдача|общая скидка|скид|карт(?:а|ой|е|ы|у)(?:\s|:|$)|банковск|номер|товар[ы ]?$|чек|куплен|покупк|рн |облага|тип |поряд|цена|наименование|кол-во|магазин|поставщик|продавец|рег\.|место|офд|ккт|смена|оператор|платеж|заказ|возврат|приход|спасибо|скидка|бонус|кэшбэк|балл|подытог|предоплат|аванс|касса|сообщение|http|www\.)',
    caseSensitive: false,
  );

  /// Returns an exact merchant from a labeled field or a recognizable spelling.
  /// Names are used for matching only. No line item is inferred from this list.
  static String? merchantOf(String raw) {
    final lines = raw.split('\n').take(28).toList();
    for (final line in lines) {
      final label = RegExp(
        r'^(?:магазин|продавец|организация|торговая точка|наименование продавца|место расч[её]тов?)\s*[:=]\s*(.{2,240})$',
        caseSensitive: false,
      ).firstMatch(line.trim());
      if (label != null) return _field(label[1]);
    }
    const aliases = {
      'Пятёрочка': ['пятерочк', 'pyaterochka', 'pyaterochka ru'],
      'Перекрёсток': ['перекресток', 'perekrestok'],
      'Магнит': ['магнит', 'magnit'],
      'Лента': ['лента', 'lenta'],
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
    for (final line in lines.take(12)) {
      final key = ' ${normalizeName(line)} ';
      for (final e in aliases.entries) {
        if (e.value.any(
          (s) =>
              key.contains(' $s ') ||
              (s == 'пятерочк' && key.contains(' пятерочк')),
        )) {
          return e.key;
        }
      }
    }
    for (final line in lines) {
      if (RegExp(
        r'^(?:ооо|ао|пао|ип|оао|зао|азс|кафе|ресторан|кофейня|пекарня|бар)\s+.{1,190}$',
        caseSensitive: false,
      ).hasMatch(line.trim())) {
        return _field(line);
      }
    }
    return null;
  }

  static LineItem? _product(
    String line,
    String? previous,
    bool? quantityFirst,
  ) {
    String? nameOf(String? text) {
      var name = (text ?? '').trim();
      if (name.isEmpty) name = previous ?? '';
      name = name.replaceFirst(RegExp(r'^\s*№?\s*\d{1,4}[.)]\s+'), '').trim();
      if (name.isEmpty ||
          _metadata.hasMatch(name) ||
          !RegExp('[a-zа-яё]', caseSensitive: false).hasMatch(name)) {
        return null;
      }
      return name;
    }

    final cells = line
        .split(RegExp(r'\t+|[|]'))
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList();
    if (cells.length >= 4 && cells.length <= 8) {
      if (RegExp(r'^\d{1,4}\.?$').hasMatch(cells.first)) cells.removeAt(0);
      if (cells.length >= 4) {
        final qty = RegExp(
          '^($_qty'
          r')\s*'
          '$_unit'
          r'$',
          caseSensitive: false,
        );
        final q = qty.firstMatch(cells[1]);
        final alt = qty.firstMatch(cells[2]);
        final total = _onlyPrice.firstMatch(cells.last);
        final name = nameOf(cells[0]);
        if (total != null && name != null) {
          final candidates = <LineItem>[];
          for (final (quantity, unitPrice) in [
            if (quantityFirst != false || q?[2] != null) (q, cells[2]),
            if (quantityFirst != true || alt?[2] != null) (alt, cells[1]),
          ]) {
            if (quantity == null || !_onlyPrice.hasMatch(unitPrice)) continue;
            final micros = MinorUnits.parse(quantity[1]!, digits: 6);
            final price = MinorUnits.parse(unitPrice);
            final amount = MinorUnits.parse(total[1]!);
            final discount = cells.length == 5 && _onlyPrice.hasMatch(cells[3])
                ? MinorUnits.parse(cells[3])
                : 0;
            if ((MinorUnits.ratio(price, micros, 1000000) - amount - discount)
                    .abs() <=
                1) {
              candidates.add(
                LineItem(
                  name: name,
                  totalMinor: amount,
                  priceMinor: price,
                  quantityMicros: micros,
                  unit: quantity[2],
                  discountMinor: discount,
                ),
              );
            }
          }
          if (candidates.length == 1) return candidates.first;
          if (candidates.isNotEmpty) {
            return LineItem(
              name: name,
              totalMinor: candidates.first.totalMinor,
              discountMinor: candidates.first.discountMinor,
            );
          }
        }
      }
    }
    if (line.contains(RegExp('[xх×✕*]', caseSensitive: false))) {
      final m = _calculation.firstMatch(line);
      final rev = _reversed.firstMatch(line);
      final result = m ?? rev;
      if (result != null) {
        final name = nameOf(result[1]);
        if (name == null) return null;
        if (m != null &&
            rev != null &&
            m[3] == null &&
            rev[4] == null &&
            quantityFirst == null) {
          return LineItem(name: name, totalMinor: MinorUnits.parse(m[5]!));
        }
        final backwards =
            m == null ||
            (rev != null &&
                (rev[4] != null || quantityFirst == false) &&
                m[3] == null);
        final match = backwards ? rev! : result;
        final qty = match[backwards ? 3 : 2]!;
        final price = match[backwards ? 2 : 4]!;
        final unit = match[backwards ? 4 : 3];
        final total = match[5]!;
        return LineItem(
          name: name,
          quantityMicros: MinorUnits.parse(qty, digits: 6),
          unit: unit,
          priceMinor: MinorUnits.parse(price),
          totalMinor: MinorUnits.parse(total),
        );
      }
    }
    final one = _simple.firstMatch(line);
    if (one != null) {
      final name = nameOf(one[1]);
      if (name != null && !name.contains(RegExp(r'\d[.,]\d{1,2}\s|[=×*]'))) {
        return LineItem(name: name, totalMinor: MinorUnits.parse(one[2]!));
      }
    }
    return null;
  }

  static ({String? inn, String? fn, String? fd, String? fp}) _identity(
    String text,
  ) {
    // A letter can quote a previous check or print several documents
    // with an identical total. Never commit the first identity by accident.
    String? identity(String label, String digits, {bool decimal = false}) {
      final pattern = RegExp(
        r'(?:^|[\s(;,|])(?:№\s*)?(?:' +
            label +
            r')(?:\s+номер)?[\s:№#-]*(' +
            digits +
            r')(?!\d)',
        caseSensitive: false,
        multiLine: true,
      );
      String? first;
      for (final m in pattern.allMatches(text)) {
        final next = m[1]!;
        if (first != null &&
            !(decimal ? sameFiscalNumber(first, next) : first == next)) {
          throw const FormatException('multiple_receipts');
        }
        first ??= next;
      }
      return first;
    }

    final inn = identity(
      r'инн(?:\s+(?:продавца|пользователя))?',
      r'\d{10}(?:\d{2})?',
    );
    final fn = identity(
      r'фн|фискальный\s+накопитель|номер\s+фискального\s+накопителя',
      r'\d{5,24}',
    );
    final fd = identity(
      r'фд|фискальный\s+документ|номер\s+фискального\s+документа',
      r'\d{1,24}',
      decimal: true,
    );
    final fp = identity(
      r'фпд?|фискальный\s+признак(?:\s+(?:фискального\s+)?документа)?',
      r'\d{1,24}',
      decimal: true,
    );
    return (inn: inn, fn: fn, fd: fd, fp: fp);
  }

  FinanceDraft parseText(
    String raw, {
    DraftSource source = DraftSource.file,
    DateTime? received,
  }) {
    if (raw.length > maxText) throw const FormatException('limit');
    final cleaned = cleanText(raw);
    if ('\n'.allMatches(cleaned).take(20001).length > 20000) {
      throw const FormatException('limit');
    }
    // A discarded long URL or HTML line may still name a second FD.
    // Scan the full bounded document before discarding oversized rows.
    final (:inn, :fn, :fd, :fp) = _identity(cleaned);
    final lines = cleaned
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s.length <= 1024)
        .toList();
    if (lines.length > 10000 || lines.isEmpty) {
      throw const FormatException('limit');
    }
    final text = lines.join('\n');
    final merchant = merchantOf(text);
    final stamp = _date.firstMatch(_numericDates(text));
    final date = stamp != null
        ? documentDate('${stamp[1]}${stamp[2] == null ? '' : ' ${stamp[2]}'}')
        : received;
    if (date == null) throw const FormatException('date');
    final totals = <int>{};
    int discount = 0;
    int? last;
    final items = <LineItem>[];
    final blocks = _ReceiptBlocks(lines, merchant);
    bool uncertain = blocks.incomplete;
    for (final (i, line) in lines.indexed) {
      if (blocks.consumed.contains(i)) continue;
      final total = _total.firstMatch(line);
      if (total != null) {
        totals.add(MinorUnits.parse(total[1]!));
        last ??= i;
      } else if (_totalHeader.hasMatch(line) &&
          i + 1 < lines.length &&
          _onlyPrice.hasMatch(lines[i + 1])) {
        totals.add(MinorUnits.parse(lines[i + 1]));
        last ??= i;
      }
      final reduction = _discount.firstMatch(line);
      if (reduction != null) discount = MinorUnits.parse(reduction[1]!);
    }
    if (totals.length != 1 || totals.first <= 0) {
      throw const FormatException('total');
    }
    String? capture(String pattern) {
      final v = RegExp(
        pattern,
        caseSensitive: false,
        multiLine: true,
      ).firstMatch(text);
      return v?[1];
    }

    final payment = capture(
      r'^(безналичн[а-яё ]*|банковской картой|оплата картой|наличными|электронными|сбп)\s*(?:[:\d]|$)',
    )?.trim();
    final refund = RegExp(
      r'возврат\s+прихода|чек\s+возврата|возврат\s+покупки',
      caseSensitive: false,
    ).hasMatch(text);
    bool? quantityFirst;
    _ReceiptColumns? columns;
    for (final (i, line) in lines.indexed) {
      LineItem? product = blocks.items[i];
      if (product != null) {
        columns = null;
      } else {
        if (blocks.consumed.contains(i)) continue;
        final cells = _ReceiptColumns.split(line);
        final header = _ReceiptColumns.header(cells);
        if (header != null) {
          columns = header;
          continue;
        }
        if (i == last || _total.hasMatch(line) || _totalHeader.hasMatch(line)) {
          columns = null;
          continue;
        }
        if (line.contains('://') || _date.hasMatch(line)) continue;
        if (columns != null && cells.length > 1) {
          product = columns.item(cells);
          if (product == null) {
            if (!_metadata.hasMatch(line)) uncertain = true;
            continue;
          }
        } else {
          columns = null;
          // Outside a labelled table, do not treat promotions or payment
          // details following the total as additional basket lines.
          if (i >= (last ?? 0)) continue;
          final key = line.toLowerCase();
          final q = key.indexOf(RegExp(r'кол-?во|количество|кол\.'));
          final p = key.indexOf('цена');
          if (q >= 0 && p >= 0) {
            quantityFirst = q < p;
            continue;
          }
          if (_metadata.hasMatch(line)) continue;
          product = _product(
            line,
            i > 0 && !blocks.consumed.contains(i - 1) ? lines[i - 1] : null,
            quantityFirst,
          );
          if (product == null) continue;
        }
      }
      if (items.length >= 1000) throw const FormatException('items');
      if (product.inconsistentPrice) uncertain = true;
      items.add(product);
    }
    final reliable = fn != null && fd != null && fp != null;
    final checked = RegExp(
      r'кассовый\s+чек|электронный\s+чек|чек\s+№|фискальный\s+документ',
      caseSensitive: false,
    ).hasMatch(text);
    return FinanceDraft(
      merchant: merchant ?? 'Кассовый чек',
      date: date,
      totalMinor: totals.single,
      source: source,
      receipt: true,
      kind: refund ? FlowKind.refund : FlowKind.expense,
      dateOnly: stamp?[2] == null,
      discountMinor: discount,
      inn: inn,
      fn: fn,
      fd: fd,
      fp: fp,
      paymentMethod: payment,
      items: items,
      needsReview:
          uncertain ||
          stamp == null ||
          merchant == null ||
          (!reliable && !checked) ||
          RegExp(
            r'коррекц|возврат расхода|расходный чек',
            caseSensitive: false,
          ).hasMatch(text),
    );
  }
}
