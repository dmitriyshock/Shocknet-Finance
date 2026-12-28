import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:monekin/app/shocknight/ai_settings.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/voice_page.dart';
import 'package:monekin/core/services/shocknight/groq.dart';
import 'package:monekin/core/services/shocknight/model_request.dart';
import 'package:monekin/core/services/shocknight/plan_sign_in.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp, capture;
import 'memory_vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  late AiAccess access;
  final client = MockClient(
    (req) async => throw StateError('Unexpected HTTP request'),
  );
  setUpAll(setupUi);
  setUp(() async {
    db = await financeFixture();
    final vault = MemoryVault();
    access = AiAccess(vault, PlanSignIn(vault, client), GroqKeys(vault));
  });
  tearDown(() async {
    await db.close();
  });
  for (final width in [320.0, 390.0]) {
    void size(WidgetTester tester) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, width > 350 ? 844 : 640);
      addTearDown(tester.view.reset);
    }

    testWidgets('AI settings never connect without explicit opt-in $width', (
      tester,
    ) async {
      size(tester);
      final frame = GlobalKey();
      await tester.pumpWidget(
        testApp(
          AiSettingsPage(access: access, client: client),
          frame,
          night: width == 320,
          scale: width == 320 ? 1.16 : 1,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(t.sf.only_device), findsOneWidget);
      await capture(tester, frame, 'ai-${width.toInt()}');
      await tester.ensureVisible(find.text(t.sf.add_key));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.sf.add_key));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsWidgets);
      expect((await access.selected()).provider, AiProvider.local);
    });
    testWidgets(
      'voice transcript requires confirmation before posting all three editable rows $width',
      (tester) async {
        size(tester);
        final frame = GlobalKey();
        await tester.pumpWidget(
          testApp(
            VoicePage(db, access: access),
            frame,
            night: width == 320,
            scale: width == 320 ? 1.15 : 1,
          ),
        );
        await tester.pumpAndSettle();
        await capture(tester, frame, 'voice-${width.toInt()}');
        final semantics = tester.ensureSemantics();
        expect(find.bySemanticsLabel(t.sf.record), findsOneWidget);
        semantics.dispose();
        await tester.tap(find.byIcon(Icons.mic_none_rounded));
        await tester.pumpAndSettle();
        expect(find.text(t.sf.key_needed), findsOneWidget);
        await tester.tap(find.text(t.sf.cancel));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextField),
          'Сегодня заправился на полторы тысячи, купил продуктов на две тысячи триста и подстригся за пятьсот пятьдесят рублей',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(t.sf.speech_parse));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(t.sf.selected_n(n: 3)), findsOneWidget);
        expect(find.text(t.sf.pending_review), findsNothing);
        expect(find.textContaining('Карта'), findsWidgets);
        expect(await db.select(db.transactions).get(), isEmpty);
        await tester.tap(find.text(t.sf.import_selected));
        await tester.pumpAndSettle();
        expect(find.text(t.sf.check_total), findsNothing);
        expect(find.textContaining(t.sf.speech_check), findsOneWidget);
        expect(find.textContaining(MinorUnits.rub(435000)), findsOneWidget);
        await tester.tap(find.text(t.sf.cancel));
        await tester.pumpAndSettle();
        expect(await db.select(db.transactions).get(), isEmpty);
        await tester.tap(find.text(t.sf.import_selected));
        await tester.pumpAndSettle();
        await tester.tap(find.text(t.sf.proceed));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final posted = await db.select(db.transactions).get();
        expect(
          posted.map((e) => e.valueMinor),
          unorderedEquals([-150000, -230000, -55000]),
        );
        expect(posted.every((e) => e.accountID == 'sf-card'), isTrue);
      },
    );
  }
}
