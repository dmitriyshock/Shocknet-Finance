import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/entry_editor.dart';
import 'package:monekin/app/shocknight/import_preview.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp, capture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  setUpAll(setupUi);
  setUp(() async => db = await financeFixture());
  tearDown(() async => db.close());
  final original = FinanceDraft(
    merchant: 'Кафе',
    totalMinor: 38125,
    date: DateTime(2026, 1, 1, 10, 20),
    source: DraftSource.camera,
    accountId: 'sf-card',
    receipt: true,
    needsReview: true,
  );
  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  for (final width in [320.0, 390.0]) {
    testWidgets(
      'review receipt identifiers before recording and keep the original spelling $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, width > 350 ? 840 : 690);
        addTearDown(tester.view.reset);
        final frame = GlobalKey();
        FinanceDraft? edited;
        await tester.pumpWidget(
          RepaintBoundary(
            key: frame,
            child: testApp(
              Builder(
                builder: (ctx) => FilledButton(
                  onPressed: () async =>
                      edited = await editDraft(ctx, db, draft: original),
                  child: const Text('Open'),
                ),
              ),
              GlobalKey(),
              scale: width == 320 ? 1.18 : 1,
              night: width == 320,
            ),
          ),
        );
        await tap(tester, find.text('Open'));
        expect(find.text(t.sf.review_receipt), findsOneWidget);
        await tap(tester, find.text(t.sf.review_receipt));
        Finder field(String name) => find.byKey(ValueKey('receipt-$name'));
        Future<void> enter(String name, String value) async {
          final f = field(name);
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.enterText(f, value);
          await tester.pumpAndSettle();
        }

        await capture(tester, frame, 'fiscal-${width.toInt()}');
        await enter('inn', '222');
        await tap(tester, find.text(t.sf.confirm));
        expect(find.text(t.sf.inn_length), findsOneWidget);
        await enter('inn', '1234567890');
        await enter('fn', '0000123456789012');
        await enter('fd', '00054');
        await enter('fp', '005678');
        await enter('method', 'Карта');
        await enter('discount', '2,401');
        await tap(tester, find.text(t.sf.confirm));
        expect(find.text(t.sf.invalid), findsOneWidget);
        await enter('discount', '2,40');
        await tap(tester, find.text(t.sf.confirm));
        expect(find.textContaining('00054'), findsOneWidget);
        expect(await db.select(db.transactions).get(), isEmpty);
        await tap(tester, find.text(t.sf.save));
        expect(edited!.discountMinor, 240);
        expect(edited!.inn, '1234567890');
        expect(edited!.needsReview, isFalse);
        final service = LedgerService(db);
        final tx = (await service.save(edited!, confirmed: true)).tx!;
        final kept = await service.draftFor(tx);
        expect(kept.fn, '0000123456789012');
        expect(kept.fp, '005678');
        expect(kept.fd, '00054');
        expect(kept.paymentMethod, 'Карта');
        expect(kept.items, isEmpty);
        await expectLater(
          service.updatePayment(tx, kept.copyWith(fp: '123')),
          throwsFormatException,
        );
        expect((await service.draftFor(tx)).fp, '005678');
        await service.updatePayment(
          tx,
          kept.copyWith(paymentMethod: 'Наличные'),
        );
        expect((await service.draftFor(tx)).paymentMethod, 'Наличные');
      },
    );
  }
  testWidgets(
    'batch never selects an uncertain receipt or a mismatched basket by default',
    (tester) async {
      final data = [
        original,
        original.copyWith(
          needsReview: false,
          items: const [LineItem(name: 'Кофе', totalMinor: 1000)],
        ),
        original.copyWith(needsReview: false),
      ];
      await tester.pumpWidget(testApp(ImportPreview(db, data), GlobalKey()));
      await tester.pumpAndSettle();
      expect(find.text(t.sf.pending_review), findsOneWidget);
      expect(find.text(t.sf.selected_n(n: 1)), findsOneWidget);
      await tap(tester, find.text(t.sf.deselect));
      await tap(tester, find.text(t.sf.select_all));
      await tap(tester, find.text(t.sf.import_selected));
      expect(find.textContaining(t.sf.review_count(n: 2)), findsOneWidget);
      await tap(tester, find.text(t.sf.cancel));
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );
}
