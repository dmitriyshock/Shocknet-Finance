import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/gmail_page.dart';
import 'package:monekin/app/shocknight/import_preview.dart';
import 'package:monekin/app/shocknight/receipts_panel.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp, capture;
import 'receipt_parser_test.dart' show ofdExample;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  final draft = const ReceiptParser().parse(ofdExample).single;
  setUpAll(setupUi);
  setUp(() async {
    db = await financeFixture();
  });
  tearDown(() async {
    await db.close();
  });
  void size(WidgetTester tester, double width) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, width > 350 ? 840 : 640);
    addTearDown(tester.view.reset);
  }

  for (final width in [320.0, 390.0]) {
    testWidgets('receipt inbox shows totals, history and review queue $width', (
      tester,
    ) async {
      size(tester, width);
      final frame = GlobalKey();
      await LedgerService(db).save(draft, confirmed: true);
      await LedgerService(db).recordProblem(
        source: DraftSource.gmail,
        subject: 'Чек за доставку',
        reason: 'unrecognized',
      );
      await tester.pumpWidget(
        testApp(
          ReceiptsPanel(db, 0, onReceipt: () {}, onGmail: () {}),
          frame,
          night: width == 320,
          scale: width == 320 ? 1.18 : 1,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Лента'), findsOneWidget);
      await capture(tester, frame, 'receipts-${width.toInt()}');
      await tester.tap(find.textContaining(t.sf.review).first);
      await tester.pumpAndSettle();
      expect(find.text('Чек за доставку'), findsOneWidget);
      await tester.tap(find.text('Чек за доставку'));
      await tester.pumpAndSettle();
      expect(find.text(t.sf.ignore), findsOneWidget);
      await tester.tap(find.text(t.sf.ignore));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.sf.ignore).last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(t.sf.checked), findsOneWidget);
      expect(await db.select(db.transactions).get(), hasLength(1));
    });
    testWidgets('review checkboxes and transfer validation $width', (
      tester,
    ) async {
      size(tester, width);
      final frame = GlobalKey();
      final transfer = FinanceDraft(
        merchant: 'Внутренний перевод',
        totalMinor: 170000,
        date: draft.date,
        source: DraftSource.bank,
        kind: FlowKind.transfer,
      );
      await tester.pumpWidget(
        testApp(
          ImportPreview(db, [draft, transfer]),
          frame,
          scale: width == 320 ? 1.2 : 1,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(t.sf.selected_n(n: 1)), findsOneWidget);
      expect(find.text(t.sf.select_destination), findsOneWidget);
      await capture(tester, frame, 'preview-${width.toInt()}');
      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();
      expect(find.text(t.sf.selected_n(n: 0)), findsOneWidget);
      expect(await db.select(db.transactions).get(), isEmpty);
    });
    testWidgets(
      'mail setup supports configurable interval and account $width',
      (tester) async {
        size(tester, width);
        final frame = GlobalKey();
        await tester.pumpWidget(
          testApp(
            const MailForm({'sf-card': 'Карта', 'sf-cash': 'Наличные'}),
            frame,
            night: width == 320,
            scale: width == 320 ? 1.1 : 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Карта'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capture(tester, frame, 'gmail-${width.toInt()}');
        await tester.tap(find.text('Карта'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Наличные'));
        await tester.pumpAndSettle();
        expect(find.text('Наличные'), findsOneWidget);
        await tester.ensureVisible(find.text(t.sf.frequency));
        await tester.pumpAndSettle();
        await tester.tap(find.text(t.sf.frequency));
        await tester.pumpAndSettle();
        await tester.tap(find.text(t.sf.hours(n: 1)));
        await tester.pumpAndSettle();
        expect(find.text(t.sf.minutes(n: 60)), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
