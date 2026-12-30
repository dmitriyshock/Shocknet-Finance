import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/bank_page.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/import_preview.dart';
import 'package:monekin/core/services/shocknight/bank_reader.dart';
import 'package:monekin/core/services/shocknight/documents.dart';

import 'bank_test.dart' show statement;
import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp, capture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  setUpAll(setupUi);
  setUp(() async {
    db = await financeFixture();
  });
  tearDown(() async {
    await db.close();
  });
  test('PDF exclusions explain counts in Russian without payment data', () {
    final s = statementExclusions({
      SkipReason.foreign: 2,
      SkipReason.conflict: 1,
      SkipReason.status: 3,
    });
    expect(s, contains('Пропущенные строки · 6'));
    expect(s, contains('Другая валюта (2)'));
    expect(s, contains('Противоречивые значения (1)'));
    expect(s, contains('Не проведена или статус неизвестен (3)'));
  });
  for (final width in [320.0, 390.0]) {
    testWidgets('map statement columns without writing at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, width > 350 ? 840 : 640);
      addTearDown(tester.view.reset);
      final frame = GlobalKey();
      final tables = BankReader.parse(DocumentInput.text(statement));
      await tester.pumpWidget(
        testApp(
          StatementMapping(
            db,
            tables,
            const {'sf-card': 'Карта', 'sf-cash': 'Наличные'},
            const {'7777': 'sf-cash'},
          ),
          frame,
          night: width == 320,
          scale: width == 320 ? 1.17 : 1,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await capture(tester, frame, 'bank-${width.toInt()}');
      expect(find.text(t.sf.bank_card_match), findsOneWidget);
      await tester.tap(find.text('Карта'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Наличные'));
      await tester.pumpAndSettle();
      expect(find.text('Наличные'), findsOneWidget);
      expect(await db.select(db.transactions).get(), isEmpty);
    });
  }
  testWidgets('ambiguous and incoming own transfers are not preselected', (
    tester,
  ) async {
    final entries = BankReader.parse(
      DocumentInput.text(
        'date,description,amount\n11.11.2026,Перевод между счетами,510\n11.11.2026,Перевод СБП,-50',
      ),
    ).single.read(account: 'sf-card').drafts;
    await tester.pumpWidget(testApp(ImportPreview(db, entries), GlobalKey()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(t.sf.selected_n(n: 0)), findsOneWidget);
    expect(find.text(t.sf.select_destination), findsOneWidget);
    expect(await db.select(db.transactions).get(), isEmpty);
  });
}
