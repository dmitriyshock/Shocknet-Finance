import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/database/services/shocknight/category_matcher.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/documents.dart';
import 'package:monekin/core/services/shocknight/groq.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/voice_parser.dart';

import 'database_fixture.dart';
import 'memory_vault.dart';

void main() {
  const parser = VoiceParser(
    accounts: {'sf-card': 'Карта', 'sf-cash': 'Наличные', 'sb': 'Сбер'},
  );
  final now = DateTime(2026, 1, 1, 12, 23);
  test('One Russian sentence yields three correctly categorized expenses, awaiting review', () async {
    final db = await financeFixture();
    addTearDown(db.close);
    final matcher = await CategoryMatcher.load(db);
    final result = parser.parse(
      'Сегодня заправился на полторы тысячи, купил продуктов на две тысячи триста и подстригся за пятьсот пятьдесят рублей.',
      now: now,
    );
    expect(result.unresolved, isEmpty);
    expect(result.drafts.map((d) => d.totalMinor), [150000, 230000, 55000]);
    expect(result.drafts.map((d) => matcher.classify(d).categoryId), [
      '5_2',
      '2_2',
      '1_4',
    ]);
    expect(
      result.drafts.every(
        (d) => d.date == now && d.source == DraftSource.voice && d.needsReview,
      ),
      isTrue,
    );
    expect(await db.select(db.transactions).get(), isEmpty);
  });
  test('Russian amounts, decimal scale, grouped amounts and kopecks', () {
    for (final e in {
      'две тысячи пятьсот один рубль и пятьдесят копеек': 250150,
      '1 234,56 ₽': 123456,
      'две с половиной тысячи': 250000,
      'полтора миллиона': 150000000,
      'один миллион сто двадцать три тысячи четыреста семьдесят семь рублей':
          112347700,
      'сто рублей семь копеек': 10007,
      '55 коп.': 55,
      '750.10': 75010,
      '1,5 тысячи': 150000,
    }.entries) {
      expect(SpokenAmounts.scan(e.key).single.minor, e.value, reason: e.key);
    }
  });
  test('Supports dates across year boundary and payment account hints', () {
    final parsed = parser.parse(
      'Вчера в 19:45 такси за 1 255,99 картой, кофе 200 наличными, сегодня Сбер зарплата 75000',
      now: now,
    );
    expect(parsed.drafts.map((d) => d.accountId), ['sf-card', 'sf-cash', 'sb']);
    expect(parsed.drafts.map((d) => d.totalMinor), [125599, 20000, 7500000]);
    expect(parsed.drafts.first.date, DateTime(2025, 12, 31, 19, 45));
    expect(parsed.drafts.last.date, now);
    expect(parsed.drafts.last.kind, FlowKind.income);
    expect(
      parser
          .parse('12 декабря заправился на 1500 рублей', now: now)
          .drafts
          .single
          .date,
      DateTime(2025, 12, 12),
    );
    expect(
      parser
          .parse('01.10.2025 возврат Ozon 398.02', now: now)
          .drafts
          .single
          .kind,
      FlowKind.refund,
    );
  });
  test(
    'Does not turn quantities, grade of petrol or unclear speech into amounts',
    () {
      expect(
        parser
            .parse('залил 20 литров АИ-95 за 1500 рублей')
            .drafts
            .single
            .totalMinor,
        150000,
      );
      for (final text in [
        'два литра воды',
        'бензин АИ-95',
        'цена кофе неизвестна',
        'покупка 31.02.2026 за 200',
        'такси за 150 или за 200',
        'купил пять билетов',
        'примерно 150 долларов',
      ]) {
        expect(parser.parse(text).drafts, isEmpty, reason: text);
      }
      expect(
        parser
            .parse('один кофе за сто пятьдесят рублей')
            .drafts
            .single
            .totalMinor,
        15000,
      );
    },
  );
  test('Transfer intent, missing date, subscription and one-off flag', () {
    final output = parser.parse(
      'Перевёл с карты на наличные 700, подписка 300 рублей, разовый ремонт авто 18000',
    );
    expect(output.drafts.first.kind, FlowKind.transfer);
    expect(output.drafts.first.accountId, 'sf-card');
    expect(output.drafts.first.destinationId, 'sf-cash');
    expect(output.drafts[1].subscription, isTrue);
    expect(output.drafts.last.oneOff, isTrue);
  });

  late MemoryVault vault;
  late GroqKeys keys;
  late GroqKey first, second;
  const initial = 'test_token_for_audio_0001';
  const chat = 'test_token_for_chat_0002';
  final file = DocumentInput(
    Uint8List.fromList([
      ...ascii.encode('RIFF1234WAVE'),
      ...List.filled(48, 0),
    ]),
  );
  group('Groq', () {
    setUp(() async {
      vault = MemoryVault();
      keys = GroqKeys(vault);
      first = await keys.add('Голос', initial);
      second = await keys.add('Текст', chat);
      await keys.select(GroqPurpose.chat, second.id);
    });
    test('separate explicit key assignments and metadata', () async {
      expect(await keys.get(GroqPurpose.voice), initial);
      expect(await keys.get(GroqPurpose.chat), chat);
      expect((await keys.list()).toString(), isNot(contains('test_token')));
      await expectLater(
        keys.add('Дубль', chat),
        throwsA(isA<ServiceFailure>()),
      );
      await keys.remove(first.id);
      expect(vault.values.values, isNot(contains(initial)));
      await expectLater(
        keys.get(GroqPurpose.voice),
        throwsA(isA<ServiceFailure>()),
      );
      expect(await keys.get(GroqPurpose.chat), chat);
    });
    test('supported official STT endpoint receives only the intended file and model', () async {
      final groq = GroqApi(
        keys,
        MockClient((request) async {
          expect(
            request.url.toString(),
            'https://api.groq.com/openai/v1/audio/transcriptions',
          );
          expect(request.followRedirects, isFalse);
          expect(request.headers['Authorization'], 'Bearer $initial');
          final data = latin1.decode(request.bodyBytes);
          expect(data, contains('voice.wav'));
          expect(data, contains('whisper-large-v3-turbo'));
          expect(data, contains('name="language"\r\n\r\nru'));
          expect(data, isNot(contains(chat)));
          return http.Response.bytes(
            utf8.encode('{"text":"Бензин 1500"}'),
            200,
          );
        }),
      );
      expect(
        await groq.transcribe(file, model: whisperModels.first),
        'Бензин 1500',
      );
    });
    test('rejects non-audio content, unsupported model, and rate limits without rotation', () async {
      int sends = 0;
      final groq = GroqApi(
        keys,
        MockClient((request) async {
          sends++;
          expect(request.headers['Authorization'], 'Bearer $initial');
          return http.Response('{"error":{"code":"rate_limit_exceeded"}}', 429);
        }),
      );
      await expectLater(
        groq.transcribe(
          DocumentInput.text('personal data'),
          model: whisperModels.last,
        ),
        throwsA(isA<ServiceFailure>()),
      );
      await expectLater(
        groq.transcribe(file, model: 'other'),
        throwsA(isA<ServiceFailure>()),
      );
      await expectLater(
        groq.transcribe(file, model: whisperModels.last),
        throwsA(isA<ServiceFailure>().having((e) => e.status, 'status', 429)),
      );
      expect(sends, 1);
      expect(await keys.get(GroqPurpose.voice), initial);
    });
    test('chat model list comes from live catalog and excludes speech, disabled and compound models', () async {
      final groq = GroqApi(
        keys,
        MockClient((request) async {
          expect(request.url.path, '/openai/v1/models');
          expect(request.headers['Authorization'], 'Bearer $chat');
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'llama-test'},
                {'id': 'whisper-large-v3'},
                {'id': 'groq/compound'},
                {'id': 'off', 'active': false},
              ],
            }),
            200,
          );
        }),
      );
      expect(await groq.chatModels(), {'llama-test': 'llama-test'});
    });
  });
}
