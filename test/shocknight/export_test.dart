import 'dart:convert';
import 'dart:io';

import 'package:csv/csv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/shocknight/export_service.dart';
import 'package:monekin/core/database/services/shocknight/history_service.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';
import 'package:monekin/core/services/shocknight/xlsx_reader.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  late ExportService exporter;
  final date = DateTime(2026, 1, 7, 18, 30);
  final period = ReportWindow.forDate(date);
  final ticket = FinanceDraft(
    merchant: 'Лента',
    totalMinor: 250001,
    date: date,
    accountId: 'sf-card',
    source: DraftSource.file,
    receipt: true,
    fn: '0123456789012345',
    fd: '34',
    fp: '34567',
    notes: 'Личная заметка',
    items: const [
      LineItem(
        name: 'Креветки',
        totalMinor: 200001,
        priceMinor: 200001,
        quantityMicros: 1000000,
        unit: 'кг',
      ),
      LineItem(
        name: 'Мыло',
        totalMinor: 50000,
        priceMinor: 25000,
        quantityMicros: 2000000,
        categoryId: '6_6',
      ),
    ],
    payments: const [Payment('sf-card', 150001), Payment('sf-cash', 100000)],
  );
  final salary = FinanceDraft(
    merchant: 'Зарплата',
    totalMinor: 9000000,
    date: date,
    kind: FlowKind.income,
    accountId: 'sf-card',
    source: DraftSource.manual,
  );
  final transfer = salary.copyWith(
    merchant: 'Себе',
    totalMinor: 360000,
    kind: FlowKind.transfer,
    destinationId: 'sf-cash',
  );
  final fuel = FinanceDraft(
    merchant: 'АЗС',
    totalMinor: 335701,
    date: date.add(const Duration(days: 1)),
    categoryId: '5_2',
    accountId: 'sf-card',
    source: DraftSource.manual,
    notes: 'Проверить фильтр',
  );
  setUpAll(setupUi);
  setUp(() async {
    db = await financeFixture();
    exporter = ExportService(db);
    await LedgerService(db).saveBatch(
      [
        ticket,
        salary,
        transfer,
        fuel,
        fuel.copyWith(date: DateTime(2025, 12, 10), totalMinor: 139000),
      ],
      confirmed: true,
      action: ImportAction.separate,
    );
  });
  tearDown(() async {
    await db.close();
  });

  Future<ExportFile> save(ReportData d, ExportFormat f) async {
    final result = await d.build(f);
    expect(result.mime, f.mime);
    const path = String.fromEnvironment('SCREENSHOTS');
    if (path.isNotEmpty) {
      await Directory(path).create(recursive: true);
      await File('$path/${result.name}').writeAsBytes(result.bytes);
    }
    return result;
  }

  test('CSV uses UTF-8 BOM, semicolons and typed signs without evaluating formulas', () async {
    await LedgerService(db).save(
      fuel.copyWith(
        merchant: '=1+2;"тест"',
        totalMinor: 519,
        notes: '  @SUM(12)',
      ),
    );
    final data = await exporter.read(period, notes: true);
    final file = await save(data, ExportFormat.csv);
    expect(file.bytes.take(3), [239, 187, 191]);
    final decoded = utf8.decode(file.bytes);
    expect(decoded, contains('Дата;Тип операции;'));
    final rows = Csv.excel().decode(decoded);
    final risk = rows.singleWhere((r) => r[2].toString().contains('1+2'));
    expect(risk[2], "'=1+2;\"тест\"");
    expect(risk[6], '-5,19');
    expect(risk[8], '5,19');
    expect(risk[11], "'  @SUM(12)");
    final own = rows.singleWhere((r) => r[2] == 'Себе');
    expect(own.sublist(7, 9), ['0,00', '0,00']);
  });
  test('workbook has six worksheets, dates and only one row for each purchase item', () async {
    final data = await exporter.read(period);
    expect(data.report.expense, 585702);
    expect(data.previous!.expense, 139000);
    final file = await save(data, ExportFormat.xlsx);
    final sheets = WorkbookReader.read(file.bytes);
    expect(sheets.map((e) => e.title), [
      'Сводка',
      'Операции',
      'Категории',
      'Счета',
      'Чеки',
      'Товары',
    ]);
    expect(sheets[1].rows.length, 6);
    expect(sheets[4].rows.length, 2);
    expect(sheets.last.rows.length, 3);
    expect(sheets.last.rows[1].last, '2000.01');
    expect(WorkbookReader.date(sheets.last.rows[1][1]), date);
    expect(
      sheets.expand((s) => s.rows).toString(),
      isNot(contains('Личная заметка')),
    );
    expect(sheets.first.rows[3][1], '5857.02');
  });
  test('filtered structured data discloses only included amounts and no full fiscal ID', () async {
    final data = await exporter.read(
      period,
      filter: const ReportFilter(categories: {'2'}),
    );
    final json = utf8.decode(data.structured());
    expect(json, isNot(contains(ticket.fn!)));
    expect(json, isNot(contains('Мыло')));
    expect(json, isNot(contains('АЗС')));
    expect(json, isNot(contains('Личная заметка')));
    expect(data.workbook()[t.sf.accounts]!.first.length, 3);
    final payment = const ReceiptParser().parse(json).single;
    expect(payment.totalMinor, 200001);
    expect(payment.items.single.name, 'Креветки');
    expect(payment.payments.length, 2);
    expect(
      payment.payments.fold(0, (int n, p) => n + p.amountMinor),
      payment.totalMinor,
    );
    expect(payment.needsReview, isTrue);
    final one = await exporter.read(
      period,
      filter: const ReportFilter(accounts: {'sf-card'}, receiptsOnly: true),
    );
    final part = const ReceiptParser()
        .parse(utf8.decode(one.structured()))
        .single;
    expect(part.totalMinor, 150001);
    expect(part.items.first.quantityMicros, isNull);
    expect(part.items.map((p) => p.name), ['Креветки', 'Мыло']);
  });
  test(
    'full report carries split identity, restores and validates all parts',
    () async {
      final data = await exporter.read(period);
      final json = utf8.decode((await save(data, ExportFormat.json)).bytes);
      final drafts = const ReceiptParser().parse(json);
      expect(drafts.length, 4);
      final d = drafts.singleWhere((d) => d.hasReceipt);
      expect(d.fiscal, isTrue);
      expect(d.items.length, 2);
      final dst = await financeFixture();
      try {
        await LedgerService(dst).saveBatch(drafts, confirmed: true);
        final report = await AnalyticsService(dst).report(period);
        expect(report.expense, data.report.expense);
        expect(report.accounts.map((e) => e.minor), [8154298, 260000]);
        expect(report.balance, data.report.balance + 139000);
        final all = await exporter.read(
          ReportWindow.forDate(date, WindowUnit.all),
        );
        final allDrafts = const ReceiptParser().parse(
          utf8.decode(all.structured()),
        );
        final missing = allDrafts.singleWhere(
          (op) => op.date.isBefore(period.start),
        );
        await LedgerService(dst).save(missing, confirmed: true);
        expect(
          (await AnalyticsService(dst).report(period)).accounts,
          data.report.accounts,
        );
        final obj = jsonDecode(json);
        final row = (obj['operations'] as List).singleWhere(
          (r) => r['payments'] != null,
        );
        row['payments'][0]['amountMinor'] = 0.99;
        expect(
          () => const ReceiptParser().parse(jsonEncode(obj)),
          throwsFormatException,
        );
      } finally {
        await dst.close();
      }
      final full = HistoryData.decode((await exporter.fullHistory()).bytes);
      expect(full.payments, 6);
      expect(full.receipts, 1);
      expect(full.chats, isFalse);
    },
  );
  test('private notes and item details require independent opt-in', () async {
    final data = await exporter.read(period, details: false);
    expect(data.receipts, isEmpty);
    expect(data.workbook().length, 4);
    final csv = utf8.decode(data.csvBytes());
    expect(csv, isNot(contains('Проверить фильтр')));
    expect(csv, isNot(contains('Мыло')));
    expect(utf8.decode(data.structured()), isNot(contains('Мыло')));
  });
  test(
    'offline PDF embeds fonts, totals, payments and receipt item table',
    () async {
      final data = await exporter.read(period);
      final file = await save(data, ExportFormat.pdf);
      expect(ascii.decode(file.bytes.take(5).toList()), '%PDF-');
      expect(file.bytes.length, greaterThan(12000));
      final empty = await exporter.read(ReportWindow.forDate(DateTime(2014)));
      expect(
        (await empty.build(ExportFormat.pdf)).bytes.length,
        greaterThan(6000),
      );
    },
  );
}
