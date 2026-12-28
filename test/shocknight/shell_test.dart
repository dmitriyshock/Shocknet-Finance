import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as app;
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/finance_shell.dart';
import 'package:monekin/app/shocknight/home_panel.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/user-setting/app_lock_service.dart';
import 'package:monekin/core/services/shocknight/documents.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show addExample, capture, setupUi, testApp;

class _Files extends DeviceDocuments {
  int opened = 0;
  final waiting = <DocumentInput>[];
  // Test in a fake clock without spawning the production parsing isolate.
  @override
  Future<List<FinanceDraft>> receipts(
    DocumentInput file, {
    DraftSource source = DraftSource.file,
    DateTime? received,
    String? accountId,
    bool qrOnly = false,
    void Function(String)? onContent,
  }) async => const ReceiptParser().parse(file.decode(), source: source);

  AsyncCallback? received;
  @override
  void onShare(AsyncCallback? callback) {
    received = callback;
  }

  @override
  Future<DocumentInput?> incoming() async {
    opened++;
    if (waiting.isEmpty) return null;
    final file = waiting.removeAt(0);
    if (waiting.isNotEmpty) await received?.call();
    return file;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  setUpAll(setupUi);
  setUp(() async {
    db = await financeFixture();
  });
  tearDown(() async {
    AppLockService.instance.isLocked.value = false;
    await db.close();
  });

  test('shared documents are routed by actual signatures and ambiguous PDFs stay interactive', () {
    SharedDocument kind(String value) =>
        identifySharedDocument(DocumentInput.text(value));
    expect(kind('SQLite format 3\u0000'), SharedDocument.restore);
    expect(kind(' {"format":"shocknet.history"}'), SharedDocument.restore);
    expect(kind('{"format":"shocknet.import"}'), SharedDocument.receipt);
    expect(kind('Лента, кассовый чек'), SharedDocument.receipt);
    expect(kind('Дата операции;Сумма платежа;Статус'), SharedDocument.bank);
    expect(kind('%PDF-1.6'), SharedDocument.choose);
    expect(kind('OggS'), SharedDocument.voice);
    expect(
      identifySharedDocument(DocumentInput(Uint8List.fromList([80, 75, 3, 4]))),
      SharedDocument.bank,
    );
  });

  testWidgets(
    'locked app defers cold and repeated incoming shares until authorized',
    (tester) async {
      final lock = AppLockService.instance.isLocked;
      final docs = _Files();
      lock.value = true;
      await tester.pumpWidget(
        testApp(FinanceShell(db, documents: docs), GlobalKey()),
      );
      await tester.pumpAndSettle();
      expect(docs.opened, 0);
      await docs.received!();
      await tester.pumpAndSettle();
      expect(docs.opened, 0);
      lock.value = false;
      await tester.pumpAndSettle();
      expect(docs.opened, 1);
      expect(find.text(t.sf.open_balance), findsOneWidget);
      await docs.received!();
      await tester.pumpAndSettle();
      expect(docs.opened, 2);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(docs.received, isNull);
    },
  );
  testWidgets(
    'separate shared documents wait for unlock and review one at a time',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 840);
      addTearDown(tester.view.reset);
      final docs = _Files();
      DocumentInput receipt(String store, int amount) => DocumentInput.text(
        jsonEncode({
          'format': 'shocknet.import',
          'version': 1,
          'operations': [
            {
              'merchant': store,
              'date': dayOf(DateTime.now()).toIso8601String(),
              'totalMinor': amount,
              'receipt': true,
              'accountId': 'sf-card',
            },
          ],
        }),
      );
      final lock = AppLockService.instance.isLocked;
      lock.value = true;
      docs.waiting.addAll([receipt('Лента', 35621), receipt('Магнит', 15032)]);
      await tester.pumpWidget(
        TranslationProvider(
          child: app.MaterialApp(
            locale: const Locale('ru'),
            localizationsDelegates: app.GlobalMaterialLocalizations.delegates,
            supportedLocales: const [Locale('ru')],
            home: Navigator(
              key: navigatorKey,
              onGenerateRoute: (_) => app.MaterialPageRoute(
                builder: (_) => FinanceShell(db, documents: docs),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(docs.opened, 0);
      lock.value = false;
      await tester.pumpAndSettle();
      expect(docs.opened, 1);
      expect(find.text('Лента'), findsOneWidget);
      expect(find.text('Магнит'), findsNothing);
      // A third request arrives before the first review closes.
      docs.waiting.add(receipt('Озон', 7218));
      await docs.received!();
      await tester.pumpAndSettle();
      expect(docs.opened, 1);
      await tester.tap(find.text(t.sf.save));
      await tester.pumpAndSettle();
      expect(docs.opened, 2);
      expect(find.text('Магнит'), findsOneWidget);
      expect(find.text('Озон'), findsNothing);
      // If the app is locked before the next preview, do not read a new URI.
      lock.value = true;
      Navigator.of(tester.element(find.text(t.sf.receipt_detail))).pop();
      await tester.pumpAndSettle();
      expect(docs.opened, 2);
      expect(find.text(t.sf.receipt_detail), findsNothing);
      lock.value = false;
      await tester.pumpAndSettle();
      expect(docs.opened, 3);
      expect(find.text('Озон'), findsOneWidget);
      await tester.tap(find.text(t.sf.save));
      await tester.pumpAndSettle();
      final report = tester.widget<HomePanel>(find.byType(HomePanel)).report;
      expect(report.expense, 42839);
      expect(report.entries, hasLength(2));
      expect(await db.rows('SELECT id FROM sf_receipts'), hasLength(2));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'a SEND intent opens the editor in the production Material host, persists once and reports a duplicate',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 840);
      addTearDown(tester.view.reset);
      final docs = _Files();
      await tester.pumpWidget(
        TranslationProvider(
          child: app.MaterialApp(
            locale: const Locale('ru'),
            localizationsDelegates: app.GlobalMaterialLocalizations.delegates,
            supportedLocales: const [Locale('ru')],
            home: Navigator(
              key: navigatorKey,
              onGenerateRoute: (_) => app.MaterialPageRoute(
                builder: (_) => FinanceShell(db, documents: docs),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final receipt = DocumentInput.text(
        jsonEncode({
          'format': 'shocknet.import',
          'version': 1,
          'operations': [
            {
              'merchant': 'Лента',
              'date': dayOf(DateTime.now()).toIso8601String(),
              'totalMinor': 250000,
              'receipt': true,
              'accountId': 'sf-card',
              'fn': '0000000000000001',
              'fd': '100',
              'fp': '100001',
              'items': [
                {
                  'name': 'Креветки',
                  'totalMinor': 200000,
                  'priceMinor': 200000,
                },
                {
                  'name': 'Мыло',
                  'totalMinor': 50000,
                  'priceMinor': 50000,
                  'categoryId': '6_6',
                },
              ],
            },
          ],
        }),
      );
      for (var i = 0; i < 2; i++) {
        docs.waiting.add(receipt);
        await docs.received!();
        await tester.pumpAndSettle();
        expect(find.text(t.sf.receipt_detail), findsOneWidget);
        await tester.tap(find.text(t.sf.save));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(app.SnackBar), findsOneWidget);
        final report = tester.widget<HomePanel>(find.byType(HomePanel)).report;
        expect(report.expense, 250000);
        expect(
          report.categoryTotals.map((c) => c.label),
          contains('Бытовая химия'),
        );
        expect(report.entries, hasLength(1));
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
  for (final width in [320.0, 390.0, 600.0]) {
    testWidgets(
      'all five tabs, live refresh, back action and tools at $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, width > 350 ? 840 : 640);
        addTearDown(tester.view.reset);
        final frame = GlobalKey();
        final nav = GlobalKey<FinanceShellState>();
        await tester.runAsync(() async {
          await addExample(db);
        });
        await tester.pumpWidget(
          testApp(
            Navigator(
              key: navigatorKey,
              onGenerateRoute: (_) => MaterialPageRoute(
                builder: (_) => FinanceShell(db, key: nav, documents: _Files()),
              ),
            ),
            frame,
            night: width == 320,
            scale: width == 320 ? 1.13 : 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(HomePanel), findsOneWidget);
        expect(tester.takeException(), isNull);
        for (final i in [0, 1, 2, 3, 4]) {
          await tester.tap(find.byKey(ValueKey('finance-tab-$i')));
          await tester.pumpAndSettle();
          expect(nav.currentState!.index, i);
          expect(tester.takeException(), isNull);
          if (width < 600) {
            await capture(tester, frame, 'shell-$i-${width.toInt()}');
          }
        }
        await navigatorKey.currentState!.maybePop();
        await tester.pumpAndSettle();
        expect(nav.currentState!.index, 0);
        final home = tester.widget<HomePanel>(find.byType(HomePanel));
        expect(home.report.expense, 1521930);
        await LedgerService(db).save(
          FinanceDraft(
            merchant: 'Вода',
            totalMinor: 4390,
            date: DateTime.now(),
            source: DraftSource.manual,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<HomePanel>(find.byType(HomePanel)).report.expense,
          1526320,
        );
        await tester.tap(find.byTooltip(t.sf.settings));
        await tester.pumpAndSettle();
        expect(find.text(t.sf.accounts), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }
}
