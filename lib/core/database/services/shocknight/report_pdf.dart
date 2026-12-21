import 'package:flutter/services.dart';
import 'package:monekin/core/database/utils/minor_units.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/i18n/generated/translations.g.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'analytics_service.dart';
import 'export_service.dart';

/// All fonts and artwork travel with the app, including in airplane mode.
abstract final class ReportPdf {
  static const _ink = PdfColor.fromInt(0xff142444);
  static const _aqua = PdfColor.fromInt(0xff66e3cc);
  static const _cloud = PdfColor.fromInt(0xfff0f4fa);
  static const _dim = PdfColor.fromInt(0xff53657c);
  static const _blue = PdfColor.fromInt(0xffb1c9ff);
  static const _green = PdfColor.fromInt(0xff267f74);
  static const _white = PdfColors.white;
  static const _violet = PdfColor.fromInt(0xff6968ce);
  static pw.TextStyle _style(
    double size, {
    bool strong = false,
    PdfColor color = _ink,
  }) => pw.TextStyle(
    fontSize: size,
    color: color,
    fontWeight: strong ? pw.FontWeight.bold : pw.FontWeight.normal,
  );
  static String _safe(String value) => value
      .replaceAll(RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'), ' ')
      .replaceAll('\u202f', ' ')
      .replaceAll('\u00a0', ' ');
  static String _money(int n) => _safe(MinorUnits.rub(n, trim: false));
  static pw.Widget _text(
    String text, {
    double size = 10,
    bool strong = false,
    PdfColor color = _ink,
    int? lines,
  }) => pw.Text(
    _safe(text),
    style: _style(size, strong: strong, color: color),
    maxLines: lines,
  );
  static pw.Widget _heading(String name) => pw.Padding(
    padding: const pw.EdgeInsets.only(top: 18, bottom: 9),
    child: _text(name, strong: true, size: 14),
  );

  static pw.Widget _summary(ReportData data) {
    final s = t.sf;
    final r = data.report;
    pw.Widget metric(String title, int v, PdfColor color) => pw.Expanded(
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          _text(title, size: 10, color: _blue),
          pw.SizedBox(height: 6),
          pw.SizedBox(
            height: 22,
            child: pw.FittedBox(
              alignment: pw.Alignment.centerLeft,
              fit: pw.BoxFit.scaleDown,
              child: _text(_money(v), strong: true, size: 16, color: color),
            ),
          ),
        ],
      ),
    );
    return pw.Container(
      decoration: pw.BoxDecoration(
        color: _ink,
        borderRadius: pw.BorderRadius.circular(14),
      ),
      padding: const pw.EdgeInsets.all(19),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          _text(s.export_report, size: 23, strong: true, color: _white),
          pw.SizedBox(height: 3),
          _text(reportPeriod(r.window), size: 11, color: _blue),
          pw.SizedBox(height: 20),
          pw.Row(
            children: [
              metric(s.incomes, r.income, _aqua),
              metric(s.expenses, r.expense, _white),
              metric(
                s.export_net,
                MinorUnits.sum([r.income, -r.expense]),
                _aqua,
              ),
            ],
          ),
        ],
      ),
    );
  }

  static pw.Widget _chart(List<Slice> rows) {
    final visible = rows.take(7).toList();
    final max = visible.fold<int>(
      1,
      (n, v) => v.minor.abs() > n ? v.minor.abs() : n,
    );
    return pw.Column(
      children: [
        for (final (i, row) in visible.indexed)
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 3.6),
            child: pw.Row(
              children: [
                pw.SizedBox(
                  width: 145,
                  child: _text(row.label, size: 9.5, lines: 1),
                ),
                pw.Container(
                  width: 228,
                  height: 7,
                  alignment: pw.Alignment.centerLeft,
                  decoration: pw.BoxDecoration(
                    color: _cloud,
                    borderRadius: pw.BorderRadius.circular(4),
                  ),
                  child: pw.Container(
                    width: 228 * (row.minor.abs() / max),
                    height: 7,
                    decoration: pw.BoxDecoration(
                      color: i.isEven ? _green : _violet,
                      borderRadius: pw.BorderRadius.circular(4),
                    ),
                  ),
                ),
                pw.Spacer(),
                _text(_money(row.minor), size: 9.5, strong: true),
              ],
            ),
          ),
      ],
    );
  }

  static pw.Widget _table(
    List<String> labels,
    List<List<String>> rows,
    List<double> widths,
  ) {
    assert(labels.length == widths.length);
    return pw.TableHelper.fromTextArray(
      headers: labels.map(_safe).toList(),
      data: [for (final line in rows) line.map(_safe).toList()],
      border: null,
      columnWidths: {
        for (final (i, w) in widths.indexed) i: pw.FlexColumnWidth(w),
      },
      headerAlignment: pw.Alignment.centerLeft,
      cellAlignment: pw.Alignment.centerLeft,
      headerAlignments: {widths.length - 1: pw.Alignment.centerRight},
      cellAlignments: {widths.length - 1: pw.Alignment.centerRight},
      cellPadding: const pw.EdgeInsets.fromLTRB(6, 5, 6, 5),
      headerStyle: _style(9, strong: true, color: _white),
      cellStyle: _style(8.7),
      headerDecoration: const pw.BoxDecoration(color: _ink),
      oddRowDecoration: const pw.BoxDecoration(color: _cloud),
    );
  }

  static String _qty(ProjectedItem line) {
    final item = line.item;
    if (item.qtyMicros == null || item.allocatedMinor != line.amount.abs()) {
      return '—';
    }
    final value = MinorUnits.decimal(
      item.qtyMicros!,
      digits: 6,
      separator: ',',
    ).replaceFirst(RegExp(r',?0+$'), '');
    return '$value ${item.unit ?? ''}'.trim();
  }

  static Future<Uint8List> render(ReportData data) async {
    final s = t.sf;
    final r = data.report;
    final former = data.previous;
    final count =
        r.entries.length +
        data.receipts.values.fold<int>(0, (n, g) => n + g.lines.length);
    if (count > 6000) throw const FormatException('limit');
    final normal = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Nunito/Nunito-Regular.ttf'),
    );
    final bold = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Nunito/Nunito-Bold.ttf'),
    );
    final svg = await rootBundle.loadString('assets/resources/logo.svg');
    final pdf = pw.Document(
      title: s.export_report,
      author: 'Shocknet Finance',
      theme: pw.ThemeData.withFont(base: normal, bold: bold),
    );
    final rows = r.categoryTotals;
    final qty = data.receipts.values.fold<int>(0, (n, g) => n + g.lines.length);
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(36, 30, 36, 26),
        maxPages: 600,
        header: (context) => pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 16),
          child: pw.Row(
            children: [
              pw.SvgImage(svg: svg, width: 28, height: 28),
              pw.SizedBox(width: 9),
              _text('Shocknet Finance', size: 14, strong: true),
              pw.Spacer(),
              _text(reportPeriod(r.window), size: 9, color: _dim),
            ],
          ),
        ),
        footer: (context) => pw.Padding(
          padding: const pw.EdgeInsets.only(top: 14),
          child: pw.Row(
            children: [
              _text(
                'Shocknet Finance    /    RUB',
                size: 8,
                color: _dim,
                strong: true,
              ),
              pw.Spacer(),
              _text(
                '${s.export_page} ${context.pageNumber} / ${context.pagesCount}',
                size: 8,
                color: _dim,
              ),
            ],
          ),
        ),
        build: (context) => [
          _summary(data),
          pw.SizedBox(height: 10),
          _text(s.export_hint, size: 9, color: _dim),
          if (data.filtered ||
              data.receipts.values.any(
                (g) => g.included != g.receipt.totalMinor,
              ))
            _text(s.export_partial, size: 9, color: _dim),
          if (former != null) ...[
            _heading(s.period_compare),
            _table(
              [
                s.export_metric,
                reportPeriod(r.window),
                reportPeriod(former.window),
                s.difference,
              ],
              [
                for (final e in <String, int Function(FinanceReport)>{
                  s.incomes: (a) => a.income,
                  s.expenses: (a) => a.expense,
                  s.average: (a) => a.average,
                }.entries)
                  [
                    e.key,
                    _money(e.value(r)),
                    _money(e.value(former)),
                    _money(e.value(r) - e.value(former)),
                  ],
              ],
              [1.1, 1.42, 1.42, 1.12],
            ),
          ],
          if (rows.isNotEmpty) ...[
            _heading(s.by_category),
            _chart(rows),
            if (rows.length > 7)
              _table(
                [s.category, s.purchases, s.expenses],
                [
                  for (final c in rows)
                    [c.label, c.count.toString(), _money(c.minor)],
                ],
                [3, 1, 1.5],
              ),
          ],
          if (r.storeTotals.isNotEmpty) ...[
            _heading(s.export_store),
            _chart(r.storeTotals),
          ],
          if (r.entries.isEmpty)
            _heading(s.export_no_rows)
          else ...[
            pw.NewPage(freeSpace: 112),
            _heading('${s.transactions}   /   ${r.entries.length}'),
            _table(
              [s.date, s.description, s.account, s.category, s.amount],
              [
                for (final m in r.entries)
                  [
                    reportDate(m.date),
                    [
                      m.title,
                      if (data.notes && m.notes?.isNotEmpty == true) m.notes!,
                    ].join(' · '),
                    m.account,
                    m.kind == FlowKind.transfer
                        ? reportKind(m.kind)
                        : data.categoriesFor(m),
                    _money(m.amount),
                  ],
              ],
              [.94, 1.98, 1.03, 1.32, 1.37],
            ),
          ],
          if (qty > 0) ...[
            pw.NewPage(freeSpace: 112),
            _heading('${s.items}   /   $qty'),
            _table(
              [
                s.date,
                s.merchant,
                s.item_name,
                s.quantity,
                s.price,
                s.export_included,
              ],
              [
                for (final g in data.receipts.values)
                  for (final line in g.lines)
                    [
                      reportDate(g.payments.first.date),
                      g.receipt.merchant,
                      line.item.name,
                      _qty(line),
                      line.item.unitMinor == null
                          ? '—'
                          : _money(line.item.unitMinor!),
                      _money(line.amount),
                    ],
              ],
              [1.04, 1.15, 1.9, 1, 1.2, 1.32],
            ),
          ],
        ],
      ),
    );
    return pdf.save();
  }
}
