import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/app_lock/app_lock_gate.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/pin_pad.dart';
import 'package:monekin/app/shocknight/security_page.dart';
import 'package:monekin/core/database/services/user-setting/app_lock_service.dart';
import 'package:monekin/core/services/shocknight/secret_vault.dart';

import 'home_widget_test.dart' show setupUi, testApp;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(setupUi);
  const channel = MethodChannel('com.shocknight.finance/security');
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = AppLockService.instance;
  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'clearLocalData' ? true : null;
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(DeviceVault.channel, (_) async => null);
    await service.prepare();
    messenger.setMockMethodCallHandler(DeviceVault.channel, null);
    messenger.setMockMethodCallHandler(channel, null);
  });
  Future<void> tapCode(WidgetTester tester, String code) async {
    for (final d in code.split('')) {
      await tester.tap(find.byKey(ValueKey('pin-$d')));
      await tester.pump(const Duration(milliseconds: 35));
    }
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a failed vault read closes access, PIN input has no system text field',
    (tester) async {
      messenger.setMockMethodCallHandler(
        DeviceVault.channel,
        (_) async => throw PlatformException(code: 'vault_error'),
      );
      await service.prepare();
      expect(service.isLocked.value, isTrue);
      expect(service.pinEnabled, isTrue);
      expect(calls.single.method, 'secureWindow');
      expect(calls.single.arguments, isTrue);
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            locale: const Locale('ru'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: const [Locale('ru')],
            builder: (_, child) => AppLockGate(child: child!),
            home: const Scaffold(body: Text('PRIVATE MONEY')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('PRIVATE MONEY'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      await tapCode(tester, '123456');
      expect(find.text(t.sf.pin_error), findsOneWidget);
      expect(service.isLocked.value, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
  testWidgets('two matching codes are required to create a PIN', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    String? entered;
    await tester.pumpWidget(
      testApp(
        Center(child: PinPad(create: true, onSuccess: (p) => entered = p)),
        GlobalKey(),
      ),
    );
    await tester.pumpAndSettle();
    await tapCode(tester, '000789');
    expect(entered, isNull);
    expect(find.text(t.sf.pin_confirm), findsOneWidget);
    await tapCode(tester, '000788');
    expect(entered, isNull);
    expect(find.text(t.sf.pin_mismatch), findsOneWidget);
    await tapCode(tester, '081234');
    await tapCode(tester, '081234');
    expect(entered, '081234');
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'erasure requires typing and confirmation, cancellation is safe',
    (tester) async {
      messenger.setMockMethodCallHandler(
        DeviceVault.channel,
        (_) async => null,
      );
      await service.prepare();
      expect(calls.single.arguments, isFalse);
      await tester.pumpWidget(testApp(const SecurityPage(), GlobalKey()));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(t.sf.erase));
      await tester.tap(find.text(t.sf.erase));
      await tester.pumpAndSettle();
      final button = find.widgetWithText(FilledButton, t.sf.erase);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.enterText(find.byType(TextField), 'YES');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.enterText(find.byType(TextField), t.sf.erase_phrase);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      await tester.tap(find.text(t.sf.cancel));
      await tester.pumpAndSettle();
      expect(calls.where((e) => e.method == 'clearLocalData'), isEmpty);
      expect(find.text(t.sf.erase_title), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
