import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/receipts_panel.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/receipt_inbox.dart';
import 'package:monekin/core/database/utils/finance_indexes.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp, capture;
import 'receipt_parser_test.dart' show ofdExample;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  late ReceiptInbox inbox;
  late LedgerService ledger;
  final draft = const ReceiptParser().parse(ofdExample).single;
  setUpAll(setupUi);
  setUp(() async {
    db = await financeFixture();
    await ensureFinanceIndexes(db);
    inbox = ReceiptInbox(db);
    ledger = LedgerService(db);
  });
  tearDown(() async => db.close());
  Future<void> seed(int n) async {
    await ledger.saveBatch([
      for (var i = 0; i < n; i++)
        FinanceDraft(
          merchant: 'Пятёрочка №$i',
          totalMinor: 11000 + i,
          date: draft.date,
          source: DraftSource.file,
          receipt: true,
          accountId: 'sf-card',
          fn: '1234567890123456',
          fd: '${i + 1000}',
          fp: '${54321 + i}',
        ),
    ], confirmed: true);
  }

  test('literal Russian item, fiscal, date and exact amount search return one split receipt', () async {
    await ledger.save(
      draft.copyWith(
        payments: const [Payment('sf-card', 19001), Payment('sf-cash', 50999)],
      ),
      confirmed: true,
    );
    expect(await db.select(db.transactions).get(), hasLength(2));
    for (final term in [
      'ЛЕНТА',
      'мОЛокО 2,5%',
      'ПОРОШОК',
      'охлажденная',
      'Курица охлаждённая',
      '  700,00 ₽ ',
      '21.12.2025',
      '21/12/2025',
      '2025-12-21',
      '1234567890',
      '1234567890123456',
      '0071',
    ]) {
      final page = await inbox.page(query: term, size: 1);
      expect(page.receipts, hasLength(1), reason: term);
      expect(page.next, isNull);
      expect(page.receipts.single.total, 70000);
      expect(page.receipts.single.count, 3);
      expect(page.events, isEmpty);
    }
    for (final term in ['700,01', '_', "' OR 1=1 --", 'неизвестно', '(.*)+']) {
      expect((await inbox.page(query: term)).receipts, isEmpty, reason: term);
    }
    await expectLater(inbox.page(size: 0), throwsRangeError);
    await expectLater(inbox.page(size: 101), throwsRangeError);
    await expectLater(inbox.page(query: 'x' * 201), throwsFormatException);
  });

  test(
    'boundaries are stable for ties, new arrivals and filtered results',
    () async {
      await seed(43);
      final first = await inbox.page(query: 'пятерочка', size: 5);
      expect(first.next, isNotNull);
      final names = [for (final entry in first.receipts) entry.name];
      var position = first.next;
      await ledger.save(
        draft.copyWith(
          merchant: 'Пятерочка новая',
          date: draft.date.add(const Duration(hours: 2)),
        ),
        confirmed: true,
      );
      while (position != null && names.length <= 43) {
        final page = await inbox.page(
          query: 'ПЯТЁРОЧКА',
          size: 5,
          after: position,
        );
        names.addAll(page.receipts.map((e) => e.name));
        position = page.next;
      }
      expect(position, isNull);
      expect(names, hasLength(43));
      expect(names.toSet(), {for (var i = 0; i < 43; i++) 'Пятёрочка №$i'});
      expect((await inbox.page()).receipts.first.name, 'Пятерочка новая');
      expect((await inbox.page()).receipts, hasLength(40));
    },
  );

  test('review queue and history are paged separately, without reading draft payload', () async {
    await seed(2);
    for (var i = 0; i < 19; i++) {
      await ledger.recordProblem(
        source: DraftSource.gmail,
        subject: 'Электронный чек №$i',
        reason: 'unrecognized',
        retryable: i.isOdd,
      );
    }
    await db.customStatement(
      "UPDATE sf_imports SET created='2025-12-21T18:35:12.000Z',payload='private document'",
    );
    final first = await inbox.page(
      tab: InboxTab.review,
      query: 'ЧЕК',
      size: 10,
    );
    final last = await inbox.page(
      tab: InboxTab.review,
      query: 'чек',
      size: 10,
      after: first.next,
    );
    expect(first.pending, 19);
    expect(first.events, hasLength(10));
    expect(last.events, hasLength(9));
    expect(last.next, isNull);
    expect(
      [...first.events, ...last.events].map((e) => e.id).toSet(),
      hasLength(19),
    );
    expect(first.events.every((e) => e.payload == null), isTrue);
    expect(first.receipts, isEmpty);
    expect(
      (await inbox.page(
        tab: InboxTab.history,
        query: 'private document',
      )).events,
      isEmpty,
    );
    await ledger.dismiss(first.events.first.id);
    final history = await inbox.page(tab: InboxTab.history);
    expect(history.events, hasLength(21));
    expect(history.pending, 18);
    expect((await inbox.page(tab: InboxTab.review)).events, hasLength(18));
    expect(
      (await inbox.page(tab: InboxTab.history, query: 'пятерочка')).events,
      hasLength(2),
    );
    expect(
      (await inbox.page(tab: InboxTab.history, query: '%')).events,
      isEmpty,
    );
  });

  testWidgets(
    'load more retains the previous cards and finds receipts outside the first page',
    (tester) async {
      await seed(43);
      await ledger.save(draft.copyWith(date: DateTime(2020)), confirmed: true);
      final frame = GlobalKey();
      await tester.pumpWidget(
        testApp(ReceiptsPanel(db, 0, onReceipt: () {}, onGmail: () {}), frame),
      );
      await tester.pumpAndSettle();
      final list = find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      );
      final button = find.text(t.sf.inbox_more);
      await tester.scrollUntilVisible(button, 380, scrollable: list);
      await tester.pumpAndSettle();
      expect(find.text('Лента'), findsNothing);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(button, findsNothing);
      await tester.scrollUntilVisible(
        find.text('Лента'),
        380,
        scrollable: list,
        maxScrolls: 4,
      );
      await tester.pumpAndSettle();
      expect(find.text('Лента'), findsOneWidget);
      await tester.tap(find.byTooltip(t.sf.inbox_find));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'молоко');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('Лента'), findsOneWidget);
      expect(find.textContaining('Пятёрочка'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  for (final width in [320.0, 390.0]) {
    testWidgets('on-device inbox search, clear and switch tabs $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, width < 350 ? 640 : 840);
      addTearDown(tester.view.reset);
      final frame = GlobalKey();
      await ledger.save(draft, confirmed: true);
      await seed(2);
      await tester.pumpWidget(
        testApp(
          ReceiptsPanel(db, 0, onReceipt: () {}, onGmail: () {}),
          frame,
          night: width == 320,
          scale: width == 320 ? 1.18 : 1,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(t.sf.inbox_find));
      await tester.pumpAndSettle();
      Future<void> search(String text) async {
        await tester.enterText(find.byType(TextField), text);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
      }

      await search('молоко');
      expect(find.text('Лента'), findsOneWidget);
      expect(find.textContaining('Пятёрочка'), findsNothing);
      await capture(tester, frame, 'receipt-search-${width.toInt()}');
      await search('Кофейня');
      expect(find.text(t.sf.inbox_none), findsOneWidget);
      await tester.tap(find.text(t.sf.reset));
      await tester.pumpAndSettle();
      expect(find.textContaining('Пятёрочка'), findsNWidgets(2));
      await tester.enterText(find.byType(TextField), 'молоко');
      await tester.ensureVisible(find.text(t.sf.history));
      await tester.tap(find.text(t.sf.history));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('Пятёрочка'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }
}
