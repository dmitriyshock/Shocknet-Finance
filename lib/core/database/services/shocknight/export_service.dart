import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:intl/intl.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';
import 'package:monekin/core/services/shocknight/xlsx_writer.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

import 'analytics_service.dart';
import 'history_service.dart';
import 'queries.dart';
import 'report_pdf.dart';

enum ExportFormat {
  pdf('application/pdf'),
  csv('text/csv'),
  xlsx('application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'),
  json('application/json');

  const ExportFormat(this.mime);
  final String mime;
}

typedef ExportFile = ({String name, String mime, Uint8List bytes});
typedef ReceiptGroup = ({
  SfReceipt receipt,
  List<Movement> payments,
  int included,
  List<ProjectedItem> lines,
});

String reportDate(DateTime date, {bool time = false}) =>
    DateFormat(time ? 'dd.MM.yyyy HH:mm:ss' : 'dd.MM.yyyy', 'ru').format(date);
String reportPeriod(ReportWindow value) => value.unit == WindowUnit.all
    ? t.sf.any_time
    : value.days == 1
    ? reportDate(value.start)
    : '${reportDate(value.start)} – ${reportDate(value.through)}';

String reportKind(FlowKind kind) => switch (kind) {
  FlowKind.expense => t.sf.expense,
  FlowKind.income => t.sf.income,
  FlowKind.transfer => t.sf.transfer,
  FlowKind.refund => t.sf.refund,
};

class ExportService {
  ExportService(this.db);
  final AppDB db;

  /// Hold a single SQLite read snapshot, including the comparison period.
  /// Fonts, compression, sharing and user interaction take place after commit.
  Future<ReportData> read(
    ReportWindow window, {
    ReportFilter filter = const ReportFilter(),
    ReportWindow? comparison,
    bool compare = true,
    FlowKind? kind,
    bool details = true,
    bool notes = false,
  }) => db.transaction(() async {
    final stats = AnalyticsService(db);
    final asOf = DateTime.now();
    Future<FinanceReport> selected(ReportWindow value) async {
      final result = await stats.report(value, filter: filter, now: asOf);
      if (kind == null) return result;
      return FinanceReport(
        value,
        result.entries.where((e) => e.kind == kind).toList(),
        result.accounts,
        result.categories,
      );
    }

    final current = await selected(window);
    final previous = !compare || window.unit == WindowUnit.all
        ? null
        : await selected(comparison ?? window.shift(-1));
    final groups = <String, List<Movement>>{};
    final receipts = <String, SfReceipt>{};
    if (details) {
      for (final tx in current.entries) {
        if (tx.receiptId case final String id) {
          (groups[id] ??= []).add(tx);
        }
      }
      final keys = groups.keys.toList();
      for (var start = 0; start < keys.length; start += 400) {
        final ids = keys.skip(start).take(400).toList();
        final marks = List.filled(ids.length, '?').join(',');
        for (final row in await db.rows(
          'SELECT * FROM sf_receipts WHERE id IN ($marks)',
          ids,
        )) {
          final receipt = db.sfReceipts.map(row.data);
          receipts[receipt.id] = receipt;
        }
      }
    }
    final grouped = <String, ReceiptGroup>{};
    for (final g in groups.entries) {
      final sums = <String, int>{};
      final items = <String, SfItem>{};
      for (final tx in g.value) {
        for (final p in tx.details) {
          items[p.item.id] = p.item;
          sums[p.item.id] = MinorUnits.sum([sums[p.item.id] ?? 0, p.amount]);
        }
      }
      grouped[g.key] = (
        receipt: receipts[g.key]!,
        payments: g.value,
        included: MinorUnits.sum(g.value.map((m) => m.amount.abs())),
        lines: [
          for (final item in items.values) (item: item, amount: sums[item.id]!),
        ],
      );
    }
    return ReportData(
      current,
      previous,
      grouped,
      details: details,
      notes: notes,
      filtered:
          kind != null ||
          filter.categories.isNotEmpty ||
          filter.exclude.isNotEmpty ||
          filter.skipOneOff ||
          filter.receiptsOnly ||
          filter.subscriptionsOnly ||
          filter.query.isNotEmpty,
    );
  });

  Future<ExportFile> fullHistory() async => (
    name:
        'Shocknet-History-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.json',
    mime: ExportFormat.json.mime,
    bytes: (await HistoryService(db).snapshot()).encode(),
  );
}

class ReportData {
  ReportData(
    this.report,
    this.previous,
    this.receipts, {
    required this.details,
    required this.notes,
    required this.filtered,
  });
  final FinanceReport report;
  final FinanceReport? previous;
  final Map<String, ReceiptGroup> receipts;
  final bool details, notes, filtered;
  late final accountNames = {for (final a in report.accounts) a.id: a.name};
  String category(String? id) =>
      report.categories[id]?.name ?? t.sf.uncategorized;
  String categoriesFor(Movement m) {
    if (m.kind == FlowKind.transfer) return '—';
    if (m.details.isEmpty) return category(m.categoryId);
    return m.details
        .map((i) => category(i.item.categoryId ?? m.categoryId))
        .toSet()
        .join(', ');
  }

  /// Amounts are signed on the ledger. Transfers have a source and destination
  /// but are zero in the two cash-flow columns.
  TableRows movements({bool csv = false}) {
    final s = t.sf;
    String yn(bool value) => value ? s.export_yes : s.export_no;
    return [
      [
        s.date,
        s.bank_kind,
        s.description,
        s.account,
        s.account_to,
        s.category,
        '${s.amount} (RUB)',
        s.incomes,
        s.expenses,
        s.one_off,
        s.subscription,
        if (notes) s.note,
        if (details) s.export_receipt_id,
        if (details && csv) s.items,
        s.export_tx_id,
      ],
      for (final m in report.entries)
        [
          m.date,
          reportKind(m.kind),
          m.title,
          m.account,
          accountNames[m.destinationId],
          categoriesFor(m),
          (minor: m.amount),
          (minor: m.kind == FlowKind.income ? m.amount : 0),
          (minor: m.expenseMinor),
          yn(m.oneOff),
          yn(m.subscription),
          if (notes) m.notes,
          if (details) m.receiptId,
          if (details && csv)
            m.receiptId == null
                ? null
                : m.details
                      .map(
                        (d) =>
                            '${d.item.name} · ${MinorUnits.decimal(d.amount, separator: ',')}',
                      )
                      .join(' | '),
          m.id,
        ],
    ];
  }

  TableRows get totals {
    final s = t.sf;
    final old = previous;
    return [
      [s.export_metric, s.export_actual, if (old != null) s.previous],
      [
        s.period,
        reportPeriod(report.window),
        if (old != null) reportPeriod(old.window),
      ],
      for (final entry in <String, int Function(FinanceReport)>{
        s.incomes: (r) => r.income,
        s.expenses: (r) => r.expense,
        s.export_net: (r) => MinorUnits.sum([r.income, -r.expense]),
        s.average: (r) => r.average,
        s.subscriptions: (r) => r.subscriptions,
        s.one_offs: (r) => r.oneOff,
      }.entries)
        [
          entry.key,
          (minor: entry.value(report)),
          if (old != null) (minor: entry.value(old)),
        ],
      [s.purchases, report.purchases, if (old != null) old.purchases],
    ];
  }

  Map<String, TableRows> workbook() {
    final s = t.sf;
    final fullBalance = !filtered && report.window.unit == WindowUnit.all;
    final income = <String, int>{}, expenses = <String, int>{};
    final visible = <String>{};
    for (final e in report.entries) {
      final id = e.accountId;
      visible.add(id);
      if (e.destinationId != null) visible.add(e.destinationId!);
      if (e.kind == FlowKind.income) {
        income[id] = MinorUnits.sum([income[id] ?? 0, e.amount]);
      }
      expenses[id] = MinorUnits.sum([expenses[id] ?? 0, e.expenseMinor]);
    }
    return {
      s.export_summary: totals,
      s.transactions: movements(),
      s.categories: [
        [s.category, s.expenses, s.purchases],
        for (final c in report.categoryTotals)
          [c.label, (minor: c.minor), c.count],
      ],
      s.accounts: [
        [
          s.account,
          s.incomes,
          s.expenses,
          if (fullBalance) s.opening,
          if (fullBalance) s.balance,
        ],
        for (final a in report.accounts)
          if (fullBalance || visible.contains(a.id))
            [
              a.name,
              (minor: income[a.id] ?? 0),
              (minor: expenses[a.id] ?? 0),
              if (fullBalance) (minor: a.opening),
              if (fullBalance) (minor: a.minor),
            ],
      ],
      if (details)
        s.receipts: [
          [
            s.export_receipt_id,
            s.date,
            s.merchant,
            s.bank_kind,
            s.export_included,
            s.discount,
            s.source,
          ],
          for (final g in receipts.values)
            [
              g.receipt.id,
              g.payments.first.date,
              g.receipt.merchant,
              reportKind(g.payments.first.kind),
              (minor: g.receipt.refund == 1 ? -g.included : g.included),
              if (g.included == g.receipt.totalMinor)
                (minor: g.receipt.discountMinor)
              else
                null,
              g.receipt.source,
            ],
        ],
      if (details)
        s.items: [
          [
            s.export_receipt_id,
            s.date,
            s.merchant,
            s.item_name,
            s.category,
            s.quantity,
            s.export_unit,
            s.price,
            s.discount,
            s.export_included,
          ],
          for (final g in receipts.values)
            for (final line in g.lines)
              [
                g.receipt.id,
                g.payments.first.date,
                g.receipt.merchant,
                line.item.name,
                category(line.item.categoryId ?? g.payments.first.categoryId),
                if (line.item.qtyMicros != null &&
                    line.amount.abs() == line.item.allocatedMinor)
                  (unscaled: line.item.qtyMicros!, digits: 6)
                else
                  null,
                line.item.unit,
                if (line.item.unitMinor != null)
                  (minor: line.item.unitMinor!)
                else
                  null,
                if (line.amount.abs() == line.item.allocatedMinor)
                  (minor: line.item.discountMinor)
                else
                  null,
                (minor: line.amount),
              ],
        ],
    };
  }

  static final _danger = RegExp(
    r'^[\s\x00-\x1f\u200b-\u200f\ufeff]*[=+\-@＝＋－＠]',
  );
  static String _cell(Object? value) => switch (value) {
    null => '',
    DateTime d => reportDate(d, time: true),
    RubleCell c => MinorUnits.decimal(c.minor, separator: ','),
    String text when _danger.hasMatch(text) => "'$text",
    _ => value.toString(),
  };
  Uint8List csvBytes() => utf8.encode(
    Csv.excel().encode([
      for (final row in movements(csv: true)) row.map(_cell).toList(),
    ]),
  );

  /// Collapse payments into a single fiscal document, including the selected
  /// portion only. Never copy a fiscal identity onto a subset of a receipt.
  Map<String, Object?> _operation(Movement m, ReceiptGroup? group) {
    final r = group?.receipt;
    final complete = r != null && group!.included == r.totalMinor;
    return {
      'date': m.date.toIso8601String(),
      'merchant': m.title,
      'totalMinor': group?.included ?? m.amount.abs(),
      'currency': 'RUB',
      'kind': m.kind.name,
      'accountId': m.accountId,
      if (m.destinationId != null) 'destinationId': m.destinationId,
      if (m.categoryId != null && m.details.isEmpty) 'categoryId': m.categoryId,
      if (m.oneOff) 'oneOff': true,
      if (m.subscription) 'subscription': true,
      if (notes && m.notes != null) 'notes': m.notes,
      if (group != null) ...{
        'receipt': true,
        if (group.payments.length > 1)
          'payments': [
            for (final payment in group.payments)
              {
                'accountId': payment.accountId,
                'amountMinor': payment.amount.abs(),
              },
          ],
        if (complete) ...{
          if (r.fn != null) 'fn': r.fn,
          if (r.fd != null) 'fd': r.fd,
          if (r.fp != null) 'fp': r.fp,
          if (r.inn != null) 'inn': r.inn,
          if (r.payment != null) 'paymentMethod': r.payment,
          if (r.discountMinor > 0) 'discountMinor': r.discountMinor,
        },
        'items': [
          for (final p in group.lines)
            {
              'name': p.item.name,
              'totalMinor': p.amount.abs(),
              if (p.item.categoryId != null) 'categoryId': p.item.categoryId,
              if (p.item.unit != null) 'unit': p.item.unit,
              if (p.item.qtyMicros != null &&
                  p.item.allocatedMinor == p.amount.abs())
                'quantityMicros': p.item.qtyMicros,
              if (p.item.unitMinor != null) 'priceMinor': p.item.unitMinor,
              if (p.item.discountMinor > 0 &&
                  p.item.allocatedMinor == p.amount.abs())
                'discountMinor': p.item.discountMinor,
            },
        ],
      },
    };
  }

  Uint8List structured() {
    final ids = <String>{};
    final rows = <Map<String, Object?>>[];
    final seen = <String>{};
    for (final m in report.entries) {
      if (m.details.isEmpty && m.categoryId != null) ids.add(m.categoryId!);
      if (details) {
        ids.addAll(m.details.map((p) => p.item.categoryId).whereType<String>());
        if (!seen.add(m.key)) continue;
      }
      rows.add(_operation(m, receipts[m.receiptId]));
    }
    if (rows.length > 5000) throw const FormatException('limit');
    final json = jsonEncode({
      'format': 'shocknet.import',
      'version': 1,
      'categories': {for (final id in ids) id: category(id)},
      'accounts': {
        for (final m in report.entries)
          if (accountNames.containsKey(m.accountId)) m.accountId: m.account,
      },
      'operations': rows,
    });
    if (json.length > ReceiptParser.maxText) {
      throw const FormatException('limit');
    }
    return utf8.encode(json);
  }

  Future<ExportFile> build(ExportFormat format) async {
    final w = report.window;
    final df = DateFormat('yyyy-MM-dd');
    final range = w.unit == WindowUnit.all
        ? 'All'
        : '${df.format(w.start)}_${df.format(w.through)}';
    final Uint8List bytes;
    switch (format) {
      case ExportFormat.json:
        bytes = structured();
      case ExportFormat.csv:
        bytes = csvBytes();
      case ExportFormat.xlsx:
        final sheets = workbook();
        bytes = await Isolate.run(() => WorkbookWriter.create(sheets));
      case ExportFormat.pdf:
        bytes = await ReportPdf.render(this);
    }
    if (bytes.length > 48 * 1024 * 1024) throw const FormatException('limit');
    return (
      name: 'Shocknet-$range.${format.name}',
      mime: format.mime,
      bytes: bytes,
    );
  }
}
