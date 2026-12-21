import 'dart:convert';
import 'dart:isolate';

import 'package:csv/csv.dart';
import 'package:monekin/core/database/utils/minor_units.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'documents.dart';
import 'receipt_parser.dart';
import 'xlsx_reader.dart';

enum BankColumn {
  date,
  amount,
  description,
  kind,
  currency,
  id,
  status,
  category,
  debit,
  credit,
  time,
  card,
  inn,
  amountMinor,
}

enum BankFormat { csv, json, xlsx, pdf }

enum SkipReason {
  empty,
  invalidDate,
  invalidAmount,
  description,
  foreign,
  status,
  conflict,
  invalid,
}

typedef StatementResult = ({
  List<FinanceDraft> drafts,
  Map<int, SkipReason> skipped,
});
typedef ColumnMap = Map<BankColumn, int>;
const _headers = <BankColumn, List<String>>{
  BankColumn.date: [
    'дата операции',
    'дата и время операции',
    'дата и время',
    'дата транзакции',
    'дата платежа',
    'дата',
    'date',
    'datetime',
    'date time',
    'transaction date',
    'operationdate',
    'дата проводки',
    'posted at',
    'timestamp',
  ],
  BankColumn.time: ['время операции', 'время', 'time'],
  BankColumn.amount: [
    'сумма платежа',
    'сумма в валюте счета',
    'сумма по карте',
    'сумма',
    'сумма операции',
    'сумма в рублях',
    'сумма руб',
    'сумма платежа руб',
    'amount',
    'sum',
    'value',
    'total',
    'amount rub',
    'paymentamount',
  ],
  BankColumn.amountMinor: [
    'amountminor',
    'totalminor',
    'сумма в копейках',
    'сумма коп',
  ],
  BankColumn.description: [
    'описание',
    'назначение платежа',
    'назначение',
    'описание операции',
    'наименование операции',
    'наименование',
    'получатель',
    'торговая точка',
    'контрагент',
    'merchant',
    'description',
    'details',
    'payee',
    'title',
    'name',
    'магазин',
    'магазин получатель',
    'операция',
  ],
  BankColumn.kind: [
    'вид',
    'тип операции',
    'вид операции',
    'тип',
    'направление',
    'type',
    'kind',
    'direction',
  ],
  BankColumn.currency: [
    'валюта платежа',
    'валюта счета',
    'валюта',
    'валюта операции',
    'currency',
    'currencycode',
  ],
  BankColumn.id: [
    'идентификатор операции',
    'номер операции',
    'идентификатор транзакции',
    'номер транзакции',
    'id операции',
    'transactionid',
    'transaction id',
    'operationid',
    'банковский id',
    'id',
    'bankid',
    'ref',
    'reference',
  ],
  BankColumn.status: ['статус', 'статус операции', 'состояние', 'status'],
  BankColumn.category: ['категория', 'категория операции', 'category'],
  BankColumn.debit: [
    'расход',
    'расходы',
    'списание',
    'дебет',
    'сумма списания',
    'debit',
    'withdrawal',
    'расход руб',
    'сумма по дебету',
  ],
  BankColumn.credit: [
    'доход',
    'приход',
    'кредит',
    'зачисление',
    'поступление',
    'сумма поступления',
    'credit',
    'deposit',
    'приход руб',
    'сумма по кредиту',
  ],
  BankColumn.card: ['номер карты', 'карта', 'card', 'cardnumber'],
  BankColumn.inn: [
    'инн',
    'инн получателя',
    'инн продавца',
    'инн контрагента',
    'inn',
  ],
};

ColumnMap suggestColumns(List<String> labels) {
  final names = labels.map(normalizeName).toList();
  final result = <BankColumn, int>{};
  for (final entry in _headers.entries) {
    for (final alias in entry.value) {
      final i = names.indexOf(alias);
      if (i >= 0) {
        result[entry.key] = i;
        break;
      }
    }
  }
  if (result.containsKey(BankColumn.amountMinor)) {
    result.remove(BankColumn.amount);
  }
  return result;
}

bool mapped(ColumnMap map) =>
    map.containsKey(BankColumn.date) &&
    map.containsKey(BankColumn.description) &&
    (map.containsKey(BankColumn.amount) ||
        map.containsKey(BankColumn.amountMinor) ||
        map.containsKey(BankColumn.debit) ||
        map.containsKey(BankColumn.credit));

int statementAmount(String value, {bool minor = false}) {
  var s = cleanText(value)
      .replaceAll(RegExp(r'[\s\u2007]'), '')
      .replaceAll(RegExp(r'[–—−]'), '-');
  if (s.startsWith('(') && s.endsWith(')')) {
    s = '-${s.substring(1, s.length - 1)}';
  }
  if (s.endsWith('-')) s = '-${s.substring(0, s.length - 1)}';
  s = s.replaceFirst(RegExp(r'^(руб\.?|RUB|RUR|₽)', caseSensitive: false), '');
  if (s.contains(',') && s.contains('.')) {
    if (RegExp(
      r'^[+-]?\d{1,3}(,\d{3})+\.\d{1,2}(?:руб\.?|₽|RUB)?$',
      caseSensitive: false,
    ).hasMatch(s)) {
      s = s.replaceAll(',', '');
    } else if (RegExp(
      r'^[+-]?\d{1,3}(\.\d{3})+,\d{1,2}(?:руб\.?|₽|RUB)?$',
      caseSensitive: false,
    ).hasMatch(s)) {
      s = s.replaceAll('.', '');
    }
  }
  return MinorUnits.parse(s, digits: minor ? 0 : 2);
}

class StatementTable {
  StatementTable(
    this.format,
    this.sheet,
    this.hash,
    this.ordinal, {
    this.unreadable = 0,
  }) {
    if (sheet.rows.isEmpty || sheet.rows.length > 10050) {
      throw const FormatException('rows');
    }
    for (final r in sheet.rows) {
      if (r.length > 100 || r.any((s) => s.length > 4096)) {
        throw const FormatException('columns');
      }
    }
  }
  final BankFormat format;
  final BookSheet sheet;
  final String hash;
  final int ordinal;
  final int unreadable;
  late final int headerIndex = _header();
  int _header() {
    var score = -1, index = 0;
    for (final (i, row) in sheet.rows.take(45).indexed) {
      final m = suggestColumns(row);
      final v = m.length + (mapped(m) ? 100 : 0);
      if (v > score) {
        index = i;
        score = v;
      }
    }
    return index;
  }

  late final List<String> headers = sheet.rows[headerIndex];
  late final ColumnMap defaults = suggestColumns(headers);
  bool get tbank {
    final fields = headers.map(normalizeName);
    return fields.contains('дата операции') &&
        fields.contains('сумма платежа') &&
        (fields.contains('валюта платежа') || fields.contains('кэшбэк'));
  }

  StatementResult read({
    required String account,
    ColumnMap? columns,
    Map<String, String> cards = const {},
    bool invertSign = false,
    bool noHeader = false,
  }) {
    final map = columns ?? defaults;
    if (!mapped(map) ||
        map.values.any((i) => i < 0 || i >= headers.length) ||
        map.values.toSet().length != map.length ||
        map.containsKey(BankColumn.amount) &&
            map.containsKey(BankColumn.amountMinor)) {
      throw const FormatException('mapping');
    }
    final drafts = <FinanceDraft>[], skipped = <int, SkipReason>{};
    final offset = noHeader ? 0 : headerIndex + 1;
    if (sheet.rows.length - offset > 10000) throw const FormatException('rows');
    for (int row = offset; row < sheet.rows.length; row++) {
      final values = sheet.rows[row];
      String col(BankColumn key) {
        final at = map[key];
        return at == null || at >= values.length ? '' : cleanText(values[at]);
      }

      try {
        if (values.every((s) => s.trim().isEmpty)) throw SkipReason.empty;
        final status = normalizeName(col(BankColumn.status));
        if (status.isNotEmpty &&
            !const {
              'ok',
              'успешно',
              'успешная',
              'проведен',
              'проведена',
              'выполнен',
              'выполнена',
              'выполнено',
              'исполнен',
              'исполнено',
              'завершена',
              'обработана',
              'подтверждена',
              'success',
              'succeeded',
              'successful',
              'posted',
              'settled',
              'completed',
              'done',
              'paid',
            }.contains(status)) {
          throw SkipReason.status;
        }
        final currency = col(BankColumn.currency).toLowerCase();
        if (currency.isNotEmpty &&
            !const {
              '₽',
              'руб',
              'руб.',
              'р.',
              'rub',
              'rur',
              '643',
              'российский рубль',
            }.contains(currency)) {
          throw SkipReason.foreign;
        }
        final name = col(BankColumn.description)
            .replaceAll(RegExp(r'\s+'), ' ');
        if (name.isEmpty || name.length > 300) throw SkipReason.description;
        final dateValue = col(BankColumn.date);
        final timeValue = col(BankColumn.time);
        late DateTime date;
        bool dateOnly = false;
        try {
          if (format == BankFormat.xlsx &&
              RegExp(r'^\d{1,5}(?:\.\d+)?$').hasMatch(dateValue)) {
            date = WorkbookReader.date(dateValue, epoch1904: sheet.epoch1904);
            dateOnly = date.hour == 0 && date.minute == 0 && date.second == 0;
          } else if (format == BankFormat.json &&
              RegExp(r'^\d{10}(?:\d{3})?$').hasMatch(dateValue)) {
            date = documentDate(int.parse(dateValue));
          } else {
            date = documentDate(dateValue);
            dateOnly = !dateValue.contains(':') && !dateValue.contains('T');
          }
          if (timeValue.isNotEmpty) {
            if (format == BankFormat.xlsx &&
                RegExp(r'^0\.\d+$').hasMatch(timeValue)) {
              date = DateTime(date.year, date.month, date.day).add(
                Duration(seconds: (double.parse(timeValue) * 86400).round()),
              );
            } else {
              date = documentDate(
                '${date.toIso8601String().substring(0, 10)} $timeValue',
              );
            }
            dateOnly = false;
          }
        } on FormatException {
          throw SkipReason.invalidDate;
        }
        int amount;
        try {
          if (map.containsKey(BankColumn.amountMinor)) {
            amount = statementAmount(col(BankColumn.amountMinor), minor: true);
          } else if (map.containsKey(BankColumn.amount)) {
            amount = statementAmount(col(BankColumn.amount));
          } else {
            int side(BankColumn key) => ['', '-', '—'].contains(col(key))
                ? 0
                : statementAmount(col(key)).abs();
            final debit = side(BankColumn.debit),
                credit = side(BankColumn.credit);
            if (debit != 0 && credit != 0) throw SkipReason.conflict;
            amount = credit - debit;
          }
          if (amount == 0) throw SkipReason.invalidAmount;
          if (invertSign) amount = -amount;
        } on FormatException {
          throw SkipReason.invalidAmount;
        }
        final type = normalizeName(col(BankColumn.kind));
        final category = normalizeName(col(BankColumn.category));
        final label = '$type $category ${normalizeName(name)}';
        final transfer =
            const {'перевод', 'transfer', 'own transfer', 't'}.contains(type) ||
            RegExp(
              'между своими|между счетами|на свой счет|на свою карту|на собственн|внутренний перевод|перевод себе',
            ).hasMatch(label);
        final refund = RegExp('возврат|возмещени|refund|reversal')
            .hasMatch(label);
        final debit = const {
          'расход',
          'списание',
          'покупка',
          'оплата',
          'расходы',
          'expense',
          'e',
          'debit',
          'withdrawal',
          'out',
        }.contains(type);
        final credit = const {
          'доход',
          'зачисление',
          'пополнение',
          'income',
          'i',
          'credit',
          'in',
        }.contains(type);
        if (credit && amount < 0 || refund && amount < 0) {
          throw SkipReason.conflict;
        }
        final kind = transfer
            ? FlowKind.transfer
            : refund
            ? FlowKind.refund
            : debit || amount < 0
            ? FlowKind.expense
            : FlowKind.income;
        final inn = col(BankColumn.inn);
        final id = col(BankColumn.id);
        final card = RegExp(r'(\d{4})$').firstMatch(col(BankColumn.card))?[1];
        final accountId = cards[card] ?? account;
        final incoming = kind == FlowKind.transfer && amount > 0;
        final possibleTransfer =
            !transfer && RegExp('перевод|сбп').hasMatch(label);
        final item = FinanceDraft(
          merchant: name,
          totalMinor: amount.abs(),
          date: date,
          kind: kind,
          dateOnly: dateOnly,
          source: DraftSource.bank,
          accountId: incoming ? null : accountId,
          destinationId: incoming ? accountId : null,
          fileHash: digestBytes(utf8.encode('$hash/$ordinal/$row')),
          bankId: id.isEmpty ? null : id,
          inn: RegExp(r'^\d{10}(?:\d{2})?$').hasMatch(inn) ? inn : null,
          needsReview:
              format == BankFormat.pdf ||
              possibleTransfer ||
              kind == FlowKind.transfer,
        );
        if (kind != FlowKind.transfer) item.validate(confirmed: true);
        drafts.add(item);
      } on SkipReason catch (e) {
        skipped[row + 1] = e;
      } on FormatException {
        skipped[row + 1] = SkipReason.invalid;
      }
    }
    return (drafts: drafts, skipped: skipped);
  }
}

class BankReader {
  static Future<List<StatementTable>> load(
    DocumentInput input, {
    DeviceDocuments documents = const DeviceDocuments(),
  }) async {
    final extracted = input.kind == DocumentKind.pdf
        ? await documents.extract(input)
        : null;
    return Isolate.run(() => parse(input, pdfText: extracted?.text));
  }

  static List<StatementTable> parse(DocumentInput input, {String? pdfText}) {
    final hash = digestBytes(input.bytes);
    if (input.kind == DocumentKind.spreadsheet) {
      final sheets = WorkbookReader.read(input.bytes);
      return [
        for (final (i, s) in sheets.indexed)
          StatementTable(BankFormat.xlsx, s, hash, i),
      ];
    }
    if (input.kind == DocumentKind.pdf && pdfText != null) {
      return [_pdf(cleanText(pdfText), hash)];
    }
    if (input.kind != DocumentKind.text) throw const FormatException('bank');
    String text = input.decode().trim();
    if (text.startsWith('{') || text.startsWith('[')) {
      return [_json(text, hash)];
    }
    final first = text.split('\n').take(50).join('\n');
    if (first.length > 500000 ||
        RegExp('[;,\\t]').allMatches(text).length > 300000) {
      throw const FormatException('table');
    }
    final sep = RegExp(
      r'^sep=([;,\t|])\r?\n',
      caseSensitive: false,
    ).firstMatch(text);
    if (sep != null) text = text.substring(sep.end);
    final choices = sep == null ? [';', ',', '\t', '|'] : [sep[1]!];
    final scores = <String, int>{};
    for (final d in choices) {
      final lines = Csv(
        fieldDelimiter: d,
        autoDetect: false,
      ).decode(first).take(45);
      scores[d] = lines.fold(0, (prior, r) {
        if (r.length < 2 || r.length > 100) return prior;
        final cols = suggestColumns(r.cast<String>());
        final v = (mapped(cols) ? 1000 : 0) + cols.length * 100 + r.length;
        return prior > v ? prior : v;
      });
    }
    final delimiter = scores.keys.reduce(
      (a, b) => scores[a]! >= scores[b]! ? a : b,
    );
    if (scores[delimiter] == 0 || delimiter.allMatches(text).length > 240000) {
      throw const FormatException('csv');
    }
    final rows = Csv(fieldDelimiter: delimiter, autoDetect: false).decode(text);
    return [
      StatementTable(
        BankFormat.csv,
        (
          title: 'CSV',
          rows: [for (final r in rows) r.cast<String>()],
          epoch1904: false,
        ),
        hash,
        0,
      ),
    ];
  }

  static StatementTable _json(String text, String hash) {
    final root = jsonDecode(text);
    final rows = root is List
        ? root
        : root is Map
        ? (root['transactions'] ?? root['operations'] ?? root['data'])
        : null;
    if (rows is! List ||
        rows.isEmpty ||
        rows.length > 10000 ||
        root is Map && root['format'] != null) {
      throw const FormatException('bank_json');
    }
    final fields = <String>{};
    for (final row in rows) {
      if (row is! Map<String, dynamic> ||
          row.length > 100 ||
          row.values.any((v) => v is List || v is Map)) {
        throw const FormatException('row');
      }
      fields.addAll(row.keys);
      if (fields.length > 100 || fields.length * rows.length > 220000) {
        throw const FormatException('columns');
      }
    }
    final table = <List<String>>[
      fields.toList(),
      for (final row in rows)
        [for (final name in fields) row[name]?.toString() ?? ''],
    ];
    return StatementTable(
      BankFormat.json,
      (title: 'JSON', rows: table, epoch1904: false),
      hash,
      0,
    );
  }

  /// Extract only signed, unambiguous amounts. Missing or conflicting values
  /// are counted for review and never inferred from running balances.
  static StatementTable _pdf(String text, String hash) {
    if (text.length > 1000000) throw const FormatException('bank_pdf');
    final table = <List<String>>[
      ['date', 'amount', 'description', 'currency'],
    ];
    final dates = RegExp(
      r'(?:^|\n)[ \t]*(\d\d[./]\d\d[./]\d{4})(?:\s+(\d\d:\d\d(?::\d\d)?))?',
    );
    final starts = dates.allMatches(text).toList();
    final amount = RegExp(
      r'([+−–—-]\s*\d{1,3}(?:[ ]?\d{3})*[.,]\d{2})(?:\s*(₽|руб\.?|RUB|EUR|USD|€|\$))?',
      caseSensitive: false,
    );
    int missing = 0;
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
        missing++;
        continue;
      }
      final matches = amount.allMatches(value).toList();
      if (matches.isEmpty ||
          matches.map((m) => m[1]).toSet().length != 1 ||
          matches.any(
            (m) => ['EUR', 'USD', '€', r'$'].contains(m[2]?.toUpperCase()),
          )) {
        missing++;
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
        missing++;
        continue;
      }
      table.add([
        '${start[1]} ${start[2] ?? ''}'.trim(),
        matches.first[1]!,
        name,
        'RUB',
      ]);
    }
    if (table.length < 2) throw const FormatException('bank_pdf');
    return StatementTable(
      BankFormat.pdf,
      (title: 'PDF', rows: table, epoch1904: false),
      hash,
      0,
      unreadable: missing,
    );
  }
}
