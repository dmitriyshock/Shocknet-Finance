import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/finance_shell.dart';
import 'package:monekin/app/shocknight/home_panel.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/user-setting/app_lock_service.dart';
import 'package:monekin/core/services/shocknight/documents.dart';
import 'package:monekin/core/utils/unique_app_widgets_keys.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show addExample, capture, setupUi, testApp;

class _Files extends DeviceDocuments {
  int opened = 0;
  AsyncCallback? received;
  @override
  void onShare(AsyncCallback? callback) {
    received = callback;
  }

  @override
  Future<DocumentInput?> incoming() async {
    opened++;
    return null;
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
