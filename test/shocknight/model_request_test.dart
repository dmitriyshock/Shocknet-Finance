import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/services/shocknight/groq.dart';
import 'package:monekin/core/services/shocknight/model_request.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/plan_sign_in.dart';

import 'memory_vault.dart';

void main() {
  late MemoryVault vault;
  late AiAccess access;
  late ModelSelection selection;
  late GroqKeys keys;
  late List<Object> events;
  late ModelRequest request;
  final sent = <http.Request>[];
  const functions = [
    {
      'name': 'get_summary',
      'description': 'Compute local totals.',
      'parameters': {
        'type': 'object',
        'properties': {
          'query': {'type': 'string'},
        },
      },
    },
  ];
  const done = {
    'type': 'response.completed',
    'response': {'status': 'completed'},
  };
  const item = {
    'type': 'function_call',
    'call_id': 'item1',
    'name': 'get_summary',
    'arguments': '{"query":"Ozon"}',
    'namespace': 'finance',
  };
  Future<InferenceResult> run({void Function(String)? delta}) => request.run(
    selected: selection,
    instructions: 'Calculate only locally.',
    input: 'Итоги месяца',
    tools: functions,
    delta: delta,
  );
  setUp(() async {
    sent.clear();
    vault = MemoryVault();
    keys = GroqKeys(vault);
    final client = MockClient((req) async {
      sent.add(req);
      final raw = [
        for (final event in events)
          'data: ${event is String ? event : jsonEncode(event)}\r\n\r\n',
      ].join();
      return http.Response.bytes(
        utf8.encode(raw),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    });
    final plan = PlanSignIn(vault, client);
    final session = PlanSession(
      clientId: 'first',
      subject: 'subject',
      access: 'short-lived-example',
      acknowledged: true,
      expires: DateTime.now().add(const Duration(hours: 1)),
      scopes: const ['resource.invoke', 'chatgpt.tokens.use.direct'],
    );
    await vault.put('openai.session.first', jsonEncode(session));
    await plan.select('first');
    access = AiAccess(vault, plan, keys);
    expect(await access.selected(), localModel);
    await access.enable(AiProvider.chatgpt, 'from-catalog');
    selection = await access.selected();
    request = ModelRequest(access, client: client);
    events = [done];
  });
  tearDown(() {
    request.close();
  });
  test('official ChatGPT Responses stream has namespace tools, no incompatible fields or persistent state', () async {
    events = [
      {'type': 'response.output_text.delta', 'delta': 'Ваши '},
      {'type': 'response.output_text.delta', 'delta': 'расходы'},
      done,
    ];
    final pieces = <String>[];
    final result = await run(delta: pieces.add);
    expect(pieces, ['Ваши ', 'расходы']);
    expect(result.text, 'Ваши расходы');
    final q = sent.single;
    expect(q.url.toString(), 'https://api.openai.com/v1/responses');
    expect(q.headers['Authorization'], 'Bearer short-lived-example');
    expect(q.followRedirects, isFalse);
    final data = jsonDecode(utf8.decode(q.bodyBytes));
    expect(
      (data as Map).keys,
      unorderedEquals([
        'model',
        'instructions',
        'input',
        'stream',
        'store',
        'tools',
      ]),
    );
    expect(data['store'], isFalse);
    expect(data['stream'], isTrue);
    expect(data['tools'][0]['type'], 'namespace');
    expect(data['tools'][0]['name'], 'finance');
    expect(data['input'][0]['role'], 'user');
    expect(data['input'][0]['content'], 'Итоги месяца');
  });
  test('tool replay in completed response is seen only once', () async {
    events = [
      {'type': 'response.output_item.done', 'item': item},
      {
        'type': 'response.completed',
        'response': {
          'output': [item],
        },
      },
    ];
    final result = await run();
    expect(result.calls.single.name, 'get_summary');
    expect(result.calls.single.arguments['query'], 'Ozon');
  });
  test('unknown name, incomplete stream, disallowed namespace and non-object input are rejected', () async {
    for (final invalid in [
      [
        {'type': 'response.output_item.done', 'item': item},
        '[DONE]',
      ],
      [
        {
          'type': 'response.output_item.done',
          'item': {...item, 'name': 'execute_sql'},
        },
        done,
      ],
      [
        {
          'type': 'response.output_item.done',
          'item': {...item, 'namespace': 'external'},
        },
        done,
      ],
      [
        {
          'type': 'response.output_item.done',
          'item': {...item, 'arguments': '[""]'},
        },
        done,
      ],
      [
        {'type': 'response.incomplete'},
        done,
      ],
    ]) {
      events = invalid;
      await expectLater(run(), throwsA(isA<ServiceFailure>()));
    }
  });
  test(
    'disabled profiles, user cancellation and account changes prevent requests',
    () async {
      await access.disable();
      await expectLater(run(), throwsA(isA<ServiceFailure>()));
      await access.enable(AiProvider.chatgpt, 'from-catalog');
      await vault.put('openai.selected', null);
      expect(await access.selected(), localModel);
      await expectLater(run(), throwsA(isA<ServiceFailure>()));
      request.cancel();
      await expectLater(
        run(),
        throwsA(isA<ServiceFailure>().having((e) => e.code, 'code', 'cancel')),
      );
      expect(sent, isEmpty);
    },
  );
  test('Groq chat supports split function argument chunks without mixing OpenAI tokens', () async {
    await keys.add('Модель', 'example_groq_key_1234');
    await access.enable(AiProvider.groq, 'groq-model');
    selection = await access.selected();
    Map chunk(Map delta, [String? reason]) => {
      'choices': [
        {'delta': delta, 'finish_reason': reason},
      ],
    };
    events = [
      chunk({
        'tool_calls': [
          {
            'index': 0,
            'function': {'name': 'get_summary', 'arguments': '{"query":'},
          },
        ],
      }),
      chunk({
        'tool_calls': [
          {
            'index': 0,
            'function': {'arguments': '"Озон"}'},
          },
        ],
      }),
      chunk({}, 'tool_calls'),
      '[DONE]',
    ];
    final answer = await run();
    expect(answer.calls.single.arguments['query'], 'Озон');
    expect(
      sent.single.url.toString(),
      'https://api.groq.com/openai/v1/chat/completions',
    );
    expect(
      sent.single.headers['Authorization'],
      'Bearer example_groq_key_1234',
    );
    expect(
      jsonDecode(utf8.decode(sent.single.bodyBytes))['tools'][0]['type'],
      'function',
    );
    expect(
      sent.single.headers.toString(),
      isNot(contains('short-lived-example')),
    );
    await keys.remove(selection.owner);
    expect(await access.selected(), localModel);
  });
}
