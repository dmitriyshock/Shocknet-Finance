import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'groq.dart';
import 'network.dart';
import 'plan_sign_in.dart';
import 'secret_vault.dart';

enum AiProvider { local, chatgpt, groq }

typedef ModelSelection = ({AiProvider provider, String model, String owner});
typedef FunctionCall = ({String name, Map<String, dynamic> arguments});
typedef InferenceResult = ({String text, List<FunctionCall> calls});
typedef JsonObject = Map<String, dynamic>;

const localModel = (provider: AiProvider.local, model: '', owner: '');

/// Model consent is device-only. Importing financial history cannot enable
/// network inference, associate an account or unlock access to a credential.
class AiAccess {
  AiAccess(this.vault, this.plan, this.keys);
  static final device = AiAccess(
    const DeviceVault(),
    PlanSignIn.instance,
    GroqKeys.device,
  );
  final SecretVault vault;
  final PlanSignIn plan;
  final GroqKeys keys;
  static const _choice = 'assistant.active', _asr = 'assistant.whisper';
  static bool checkedName(String name) =>
      RegExp(r'^[A-Za-z0-9._:/-]{1,160}$').hasMatch(name);

  Future<ModelSelection> selected() async {
    final value = await vault.read(_choice);
    if (value == null) return localModel;
    final parsed = jsonDecode(value) as Map;
    final provider = AiProvider.values.byName(parsed['provider'] as String);
    final owner = parsed['owner'] as String;
    final model = parsed['model'] as String;
    if (provider == AiProvider.local || owner.isEmpty || !checkedName(model)) {
      return localModel;
    }
    if (provider == AiProvider.chatgpt) {
      final session = await plan.profile();
      if (session == null ||
          !session.mayUsePlan ||
          session.clientId != owner ||
          !session.acknowledged) {
        return localModel;
      }
    } else if (owner != await keys.selected(GroqPurpose.chat)) {
      return localModel;
    }
    return (provider: provider, owner: owner, model: model);
  }

  Future<void> disable() => vault.put(_choice, null);
  Future<void> enable(AiProvider provider, String model) async {
    if (provider == AiProvider.local) {
      await disable();
      return;
    }
    if (!checkedName(model)) throw const ServiceFailure('model');
    final String owner;
    if (provider == AiProvider.chatgpt) {
      final session = await plan.active();
      if (!session.acknowledged) throw const ServiceFailure('plan_permission');
      owner = session.clientId;
    } else {
      owner =
          await keys.selected(GroqPurpose.chat) ??
          (throw const ServiceFailure('no_key'));
    }
    await vault.put(
      _choice,
      jsonEncode({'provider': provider.name, 'model': model, 'owner': owner}),
    );
  }

  Future<String> whisper() async {
    final model = await vault.read(_asr);
    return whisperModels.contains(model) ? model! : whisperModels.first;
  }

  Future<void> setWhisper(String model) async {
    if (!whisperModels.contains(model)) throw const ServiceFailure('model');
    await vault.put(_asr, model);
  }

  Future<String> _bearer(ModelSelection model) async {
    if (model.provider == AiProvider.local || await selected() != model) {
      throw const ServiceFailure('sign_in');
    }
    if (model.provider == AiProvider.groq) {
      return keys.get(GroqPurpose.chat, key: model.owner);
    }
    return (await plan.active(id: model.owner)).access!;
  }
}

/// One explicitly cancellable HTTP exchange. Every tool request is parsed as
/// untrusted input. A partial SSE stream can never produce a callable tool.
class ModelRequest {
  ModelRequest(this.access, {http.Client? client})
    : client = client ?? http.Client();
  final AiAccess access;
  final http.Client client;
  bool _cancelled = false;
  bool get cancelled => _cancelled;
  void cancel() {
    _cancelled = true;
    client.close();
  }

  void close() => client.close();
  void check() {
    if (_cancelled) throw const ServiceFailure('cancel');
  }

  static const namespace = 'finance';
  Future<InferenceResult> run({
    required ModelSelection selected,
    required String instructions,
    required String input,
    List<JsonObject> tools = const [],
    List<String> context = const [],
    void Function(String)? delta,
  }) async {
    check();
    if (input.trim().isEmpty ||
        input.length > 32000 ||
        instructions.length > 14000 ||
        context.length > 4 ||
        context.any((v) => v.length > 4000) ||
        tools.length > 20) {
      throw const FormatException('input');
    }
    final token = await access._bearer(selected);
    check();
    final plan = selected.provider == AiProvider.chatgpt;
    final messages = [
      for (final v in context) {'role': 'user', 'content': v},
      {'role': 'user', 'content': input},
    ];
    final functions = [
      for (final schema in tools)
        if (plan)
          {'type': 'function', ...schema, 'strict': false}
        else
          {'type': 'function', 'function': schema},
    ];
    final payload = <String, dynamic>{
      'model': selected.model,
      'stream': true,
      if (plan) ...{
        'store': false,
        'instructions': instructions,
        'input': messages,
        if (functions.isNotEmpty)
          'tools': [
            {
              'type': 'namespace',
              'name': namespace,
              'description': 'User-selected local financial reports and reviewable drafts.',
              'tools': functions,
            },
          ],
      } else ...{
        'messages': [
          {'role': 'system', 'content': instructions},
          ...messages,
        ],
        if (functions.isNotEmpty) 'tools': functions,
      },
    };
    final request =
        bearerRequest(
            'POST',
            plan
                ? Uri.https('api.openai.com', '/v1/responses')
                : GroqApi.endpoint('chat/completions'),
            token,
          )
          ..headers.addAll({
            'Content-Type': 'application/json; charset=utf-8',
            'Accept': 'text/event-stream',
          })
          ..bodyBytes = utf8.encode(jsonEncode(payload));
    try {
      final response = await sendChecked(
        client,
        request,
        timeout: const Duration(seconds: 65),
      );
      check();
      return await _read(response.stream, plan, {
        for (final schema in tools) schema['name'] as String,
      }, delta);
    } catch (_) {
      check();
      rethrow;
    }
  }

  static Stream<String> _events(Stream<List<int>> input) async* {
    int size = 0;
    final bytes = input.timeout(const Duration(seconds: 60)).map((chunk) {
      size += chunk.length;
      if (size > 4 * 1024 * 1024) throw const ServiceFailure('too_large');
      return chunk;
    });
    StringBuffer buffer = StringBuffer();
    await for (final line
        in bytes.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) {
        if (buffer.isNotEmpty) {
          yield buffer.toString();
          buffer = StringBuffer();
        }
      } else if (line.startsWith('data:')) {
        if (buffer.isNotEmpty) buffer.writeln();
        buffer.write(line.substring(5).trimLeft());
      }
    }
    if (buffer.isNotEmpty) yield buffer.toString();
  }

  Future<InferenceResult> _read(
    Stream<List<int>> stream,
    bool plan,
    Set<String> allowed,
    void Function(String)? delta,
  ) async {
    final text = StringBuffer();
    final pending = <int, ({StringBuffer name, StringBuffer args})>{};
    final outputs = <String, JsonObject>{};
    final calls = <FunctionCall>[];
    bool complete = false, finished = false;
    void append(Object? v) {
      if (v is! String || v.isEmpty) return;
      if (text.length + v.length > 64000) {
        throw const ServiceFailure('too_large');
      }
      text.write(v);
      delta?.call(v);
    }

    void addTool(Object? name, Object? args) {
      if (name is! String ||
          !allowed.contains(name) ||
          args is! String ||
          args.length > 8192 ||
          calls.length >= 4) {
        throw const ServiceFailure('tool');
      }
      final values = jsonDecode(args);
      if (values is! JsonObject) throw const ServiceFailure('tool');
      calls.add((name: name, arguments: values));
    }

    void preserve(Object? item) {
      if (item is! JsonObject || item['type'] != 'function_call') return;
      final scope = item['namespace'];
      if (scope != null && scope != namespace) {
        throw const ServiceFailure('tool');
      }
      final id = item['call_id'] ?? item['id'];
      if (id is! String || id.isEmpty || id.length > 256) {
        throw const ServiceFailure('tool');
      }
      outputs[id] = item;
    }

    await for (final event in _events(stream)) {
      check();
      if (event == '[DONE]') {
        if (!plan) complete = finished;
        break;
      }
      final data = jsonDecode(event);
      if (data is! JsonObject) throw const ServiceFailure('bad_response');
      if (data['error'] != null ||
          data['type'] == 'error' ||
          data['type'] == 'response.failed' ||
          data['type'] == 'response.incomplete') {
        final nested = data['response'];
        final cause = data['error'] ?? (nested is Map ? nested['error'] : null);
        final code = cause is Map ? cause['code'] : data['code'];
        if (code is String && RegExp(r'^[a-z_0-9]{1,90}$').hasMatch(code)) {
          throw ServiceFailure(code);
        }
        throw const ServiceFailure('incomplete');
      }
      if (plan) {
        switch (data['type']) {
          case 'response.output_text.delta':
          case 'response.refusal.delta':
            append(data['delta']);
          case 'response.output_item.done':
            preserve(data['item']);
          case 'response.completed':
            final result = data['response'];
            if (result is Map &&
                result['status'] != null &&
                result['status'] != 'completed') {
              throw const ServiceFailure('incomplete');
            }
            if (result is Map && result['output'] is List) {
              for (final item in result['output'] as List) {
                preserve(item);
              }
            }
            complete = true;
        }
        if (complete) break;
      } else {
        final choices = data['choices'];
        if (choices is! List) throw const ServiceFailure('bad_response');
        if (choices.isEmpty) continue;
        final first = choices.first as Map;
        final reason = first['finish_reason'];
        if (reason != null) {
          if (reason != 'stop' && reason != 'tool_calls') {
            throw const ServiceFailure('incomplete');
          }
          finished = true;
        }
        final fields = first['delta'];
        if (fields is! Map) continue;
        append(fields['content']);
        for (final tool in fields['tool_calls'] as List? ?? const []) {
          final index = tool['index'];
          if (index is! int || index < 0 || index >= 4) {
            throw const ServiceFailure('tool');
          }
          final state = pending.putIfAbsent(
            index,
            () => (name: StringBuffer(), args: StringBuffer()),
          );
          final function = tool['function'];
          if (function is! Map) continue;
          if (function['name'] is String) state.name.write(function['name']);
          if (function['arguments'] is String) {
            state.args.write(function['arguments']);
          }
          if (state.name.length > 150 || state.args.length > 8192) {
            throw const ServiceFailure('tool');
          }
        }
      }
    }
    check();
    if (!complete) throw const ServiceFailure('incomplete');
    for (final item in outputs.values) {
      addTool(item['name'], item['arguments']);
    }
    for (final i in pending.keys.toList()..sort()) {
      addTool(pending[i]!.name.toString(), pending[i]!.args.toString());
    }
    if (text.toString().trim().isEmpty && calls.isEmpty) {
      throw const ServiceFailure('bad_response');
    }
    return (text: text.toString().trim(), calls: calls);
  }
}
