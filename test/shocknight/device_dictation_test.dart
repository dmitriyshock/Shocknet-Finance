import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/voice_page.dart';
import 'package:monekin/core/services/shocknight/device_dictation.dart';
import 'package:monekin/core/services/shocknight/groq.dart';
import 'package:monekin/core/services/shocknight/model_request.dart';
import 'package:monekin/core/services/shocknight/plan_sign_in.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp, capture;
import 'memory_vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const files = MethodChannel('com.shocknight.finance/documents');
  const channel = MethodChannel('com.shocknight.finance/on_device_speech');
  final bridge =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const speech = DeviceDictation();
  late AppDB db;
  late AiAccess access;
  late List<String> calls;
  setUpAll(setupUi);
  setUp(() async {
    calls = [];
    db = await financeFixture();
    final vault = MemoryVault();
    final client = MockClient(
      (req) async => throw StateError('Unexpected HTTP request'),
    );
    access = AiAccess(vault, PlanSignIn(vault, client), GroqKeys(vault));
  });
  tearDown(() async {
    bridge.setMockMethodCallHandler(files, null);
    bridge.setMockMethodCallHandler(channel, null);
    await db.close();
  });

  void install(Future<String?> Function() getPhrase) {
    bridge.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      expect(call.arguments, isNull);
      return switch (call.method) {
        'available' => true,
        'listen' => await getPhrase(),
        'cancel' => null,
        _ => throw StateError('Unexpected platform call'),
      };
    });
  }

  Future<void> start(
    WidgetTester tester, [
    double width = 390,
    http.Client Function()? connect,
  ]) async {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final frame = GlobalKey();
    await tester.pumpWidget(
      testApp(
        VoicePage(db, access: access, clientFactory: connect),
        frame,
        night: width == 320,
        scale: width == 320 ? 1.18 : 1,
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, ['available']);
    await capture(tester, frame, 'dictation-${width.toInt()}');
  }

  Future<void> listen(WidgetTester tester) async {
    await tester.ensureVisible(find.text(t.sf.device_voice));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.sf.device_voice));
    await tester.pump();
  }

  test('unavailable engine stays optional, unsafe and empty transcripts are rejected', () async {
    expect(await speech.available(), isFalse);
    for (final value in ['\u200B', 'А' * 12001]) {
      install(() async => value);
      await expectLater(speech.listen(), throwsA(isA<PlatformException>()));
    }
    install(() async => '\u202e Кофе 120 ₽ \u200B');
    expect(await speech.listen(), 'Кофе 120 ₽');
  });

  for (final width in [320.0, 390.0]) {
    testWidgets(
      'on-device dictation appends, reviews and never posts by itself at $width',
      (tester) async {
        install(
          () async => 'Купил продуктов на две тысячи триста и подстригся за пятьсот пятьдесят рублей',
        );
        await start(tester, width);
        await tester.enterText(
          find.byType(TextField),
          'Сегодня заправился на полторы тысячи',
        );
        await listen(tester);
        await tester.pumpAndSettle();
        expect(calls, ['available', 'listen']);
        expect(find.text(t.sf.key_needed), findsNothing);
        final text = tester
            .widget<TextField>(find.byType(TextField))
            .controller!
            .text;
        expect(text, startsWith('Сегодня заправился на полторы тысячи\nКупил'));
        await tester.tap(find.text(t.sf.speech_parse));
        await tester.pumpAndSettle();
        expect(find.text(t.sf.selected_n(n: 3)), findsOneWidget);
        expect(await db.select(db.transactions).get(), isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }

  Future<void> pauseAndResume(WidgetTester tester) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
  }

  for (final pending in [false, true]) {
    testWidgets(
      'background cancels a recording even with permission pending=$pending',
      (tester) async {
        install(() async => 'unused');
        await access.keys.add('Голос', 'test-voice-cancel-0001');
        final permission = Completer<void>();
        bridge.setMockMethodCallHandler(files, (call) async {
          calls.add(call.method);
          if (call.method == 'record' && pending) await permission.future;
          return null;
        });
        await start(tester);
        await tester.tap(find.byIcon(Icons.mic_none_rounded));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(calls, ['available', 'record']);
        await pauseAndResume(tester);
        permission.complete();
        await tester.pumpAndSettle();
        expect(calls, ['available', 'record', 'cancel']);
        expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);
        expect(find.text(t.sf.audio_consent), findsNothing);
        expect(await db.select(db.transactions).get(), isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Whisper only receives confirmed audio and preserves existing text',
    (tester) async {
      install(() async => 'unused');
      await access.keys.add('Голос', 'test-voice-confirm-0001');
      bridge.setMockMethodCallHandler(files, (call) async {
        calls.add(call.method);
        expect(call.method, 'open');
        expect(call.arguments, 'audio');
        return {
          'type': 'audio/wav',
          'bytes': Uint8List.fromList([
            ...ascii.encode('RIFF1234WAVE'),
            ...List.filled(48, 0),
          ]),
        };
      });
      var sent = 0;
      await start(
        tester,
        390,
        () => MockClient((request) async {
          sent++;
          expect(request.url.host, 'api.groq.com');
          expect(request.url.path, '/openai/v1/audio/transcriptions');
          expect(
            utf8.decode(request.bodyBytes, allowMalformed: true),
            isNot(contains('Кофе')),
          );
          return http.Response.bytes(
            utf8.encode(jsonEncode({'text': '\u202eБензин 1500\u200b'})),
            200,
          );
        }),
      );
      await tester.enterText(find.byType(TextField), 'Кофе 120');
      final controller = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      for (final approve in [false, true]) {
        await tester.ensureVisible(find.text(t.sf.audio_file));
        await tester.pumpAndSettle();
        await tester.tap(find.text(t.sf.audio_file));
        await tester.pumpAndSettle();
        expect(find.text(t.sf.audio_consent), findsOneWidget);
        expect(sent, 0);
        await tester.tap(find.text(approve ? t.sf.send : t.sf.cancel));
        await tester.pumpAndSettle();
        expect(sent, approve ? 1 : 0);
        expect(controller.text, approve ? 'Кофе 120\nБензин 1500' : 'Кофе 120');
        expect(await db.select(db.transactions).get(), isEmpty);
      }
      expect(calls, ['available', 'open', 'open']);
    },
  );

  for (final leave in [false, true]) {
    testWidgets('cancellation discards a late result when paused=$leave', (
      tester,
    ) async {
      final delayed = Completer<String?>();
      install(() => delayed.future);
      await start(tester);
      await tester.enterText(find.byType(TextField), 'Кофе за 110');
      await listen(tester);
      expect(find.text(t.sf.device_listening), findsOneWidget);
      if (leave) {
        await pauseAndResume(tester);
      } else {
        await tester.tap(find.text(t.sf.cancel));
      }
      delayed.complete('Бензин 9999');
      await tester.pumpAndSettle();
      expect(calls, ['available', 'listen', 'cancel']);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Кофе за 110',
      );
      expect(await db.select(db.transactions).get(), isEmpty);
    });
  }
  testWidgets(
    'no device language, no permission and no speech do not upload or replace text',
    (tester) async {
      var message = 'language';
      install(() async => throw PlatformException(code: message));
      await start(tester);
      await tester.enterText(find.byType(TextField), 'Аптека 120');
      for (final entry in {
        'language': t.sf.device_missing,
        'microphone': t.sf.microphone,
        'no_match': t.sf.audio_missing,
        'unavailable': t.sf.device_unavailable,
      }.entries) {
        message = entry.key;
        await listen(tester);
        await tester.pumpAndSettle();
        expect(find.text(entry.value), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'Аптека 120',
        );
        expect(find.text(t.sf.audio_consent), findsNothing);
      }
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(calls, ['available', 'listen', 'listen', 'listen', 'listen']);
    },
  );
}
