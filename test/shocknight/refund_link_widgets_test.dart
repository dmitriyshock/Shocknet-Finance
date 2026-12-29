import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/payment_page.dart';
import 'package:monekin/app/shocknight/refund_link_page.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/refund_links.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp, capture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  late RefundLinks links;
  late LedgerService ledger;
  late String sale;
  late RefundPosting credit;
  setUpAll(setupUi);
  setUp(() async {
    PrivateModeService.instance.setPrivateMode(false);
    db = await financeFixture();
    links = RefundLinks(db);
    ledger = LedgerService(db);
    final purchase = FinanceDraft(
      merchant: 'Перекрёсток',
      date: DateTime(2026, 1, 6, 18, 30),
      totalMinor: 32990,
      source: DraftSource.manual,
      accountId: 'sf-card',
      categoryId: '2_2',
    );
    sale = (await ledger.save(purchase)).tx!;
    await ledger.save(
      purchase.copyWith(
        merchant: 'Магазин продуктов у дома',
        totalMinor: 150099,
        date: DateTime(2026, 1, 5, 9, 20),
      ),
    );
    final bank = (await ledger.save(
      purchase.copyWith(
        merchant: 'Возврат по карте',
        kind: FlowKind.refund,
        source: DraftSource.bank,
        totalMinor: 12450,
        date: DateTime(2026, 1, 8, 12),
        bankId: 'test-refund-key',
      ),
    )).tx!;
    credit = await links.credit(bank);
  });
  tearDown(() async {
    PrivateModeService.instance.setPrivateMode(false);
    await db.close();
  });
  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final width in [320.0, 390.0]) {
    void size(WidgetTester tester) {
      tester.view.physicalSize = Size(width, width < 350 ? 640 : 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets(
      'refund search supports Russian names, accessibility and privacy at $width',
      (tester) async {
        size(tester);
        final key = GlobalKey();
        await tester.pumpWidget(
          testApp(
            RefundLinkPage(db, credit),
            key,
            night: width == 320,
            scale: width == 320 ? 1.28 : 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Перекрёсток'), findsOneWidget);
        await capture(tester, key, 'link-refund-${width.toInt()}');
        expect(tester.takeException(), isNull);
        await tester.enterText(find.byType(TextField), 'Аптека');
        await tester.pump(const Duration(milliseconds: 80));
        await tester.enterText(find.byType(TextField), 'перекресток');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(find.text('Магазин продуктов у дома'), findsNothing);
        expect(find.text('Перекрёсток'), findsOneWidget);
        PrivateModeService.instance.setPrivateMode(true);
        await tester.pumpAndSettle();
        await tap(tester, find.text('Перекрёсток'));
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.textContaining('329,90'), findsNothing);
        expect(find.textContaining('124,50'), findsNothing);
        expect(tester.takeException(), isNull);
        await tap(tester, find.text(t.sf.cancel));
        expect((await links.credit(credit.id)).original, isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
    testWidgets(
      'refund action links existing rows after consent and unlink is reversible at $width',
      (tester) async {
        size(tester);
        final key = GlobalKey();
        await tester.pumpWidget(
          testApp(
            PaymentPage(db, credit.id),
            key,
            night: width == 320,
            scale: width == 320 ? 1.15 : 1,
          ),
        );
        await tester.pumpAndSettle();
        await tap(tester, find.text(t.sf.link_refund));
        await tap(tester, find.text('Перекрёсток'));
        expect(find.textContaining(t.sf.refund_link_confirm), findsOneWidget);
        expect((await links.credit(credit.id)).original, isNull);
        await tap(tester, find.widgetWithText(FilledButton, t.sf.link_refund));
        expect((await links.credit(credit.id)).original, sale);
        expect(find.text(t.sf.pick_purchase), findsOneWidget);
        await tap(tester, find.text(t.sf.pick_purchase));
        expect(find.text(t.sf.refund_links), findsOneWidget);
        await tap(tester, find.text('Возврат по карте'));
        await tap(tester, find.text(t.sf.unlink_refund));
        expect((await links.credit(credit.id)).original, sale);
        await tap(
          tester,
          find.widgetWithText(FilledButton, t.sf.unlink_refund),
        );
        expect((await links.credit(credit.id)).original, isNull);
        expect(await db.select(db.transactions).get(), hasLength(3));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }
}
