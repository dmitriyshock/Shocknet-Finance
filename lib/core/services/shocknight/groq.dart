import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'documents.dart';
import 'network.dart';
import 'receipt_parser.dart' show cleanText;
import 'secret_vault.dart';

enum GroqPurpose { voice, chat }

typedef GroqKey = ({String id, String name, String hint});
const whisperModels = ['whisper-large-v3-turbo', 'whisper-large-v3'];

/// Separate explicit assignments for ASR and chat. No account cycling on a
/// rate-limit response, authentication error or model outage.
class GroqKeys {
  GroqKeys(this.vault);
  static final device = GroqKeys(const DeviceVault());
  final SecretVault vault;
  static const _list = 'groq.profiles';
  String _active(GroqPurpose role) => 'groq.${role.name}';
  String _secret(String id) => 'groq.value.$id';
  Future<List<GroqKey>> list() async {
    final entries = jsonDecode(await vault.read(_list) ?? '[]') as List;
    return [
      for (final e in entries)
        (
          id: e['id'] as String,
          name: e['name'] as String,
          hint: e['hint'] as String,
        ),
    ];
  }

  Future<void> _store(List<GroqKey> rows) => vault.put(
    _list,
    jsonEncode([
      for (final e in rows) {'id': e.id, 'name': e.name, 'hint': e.hint},
    ]),
  );
  static void validate(String key) {
    if (!RegExp(r'^[A-Za-z0-9._-]{16,300}$').hasMatch(key)) {
      throw const ServiceFailure('invalid_key');
    }
  }

  Future<GroqKey> add(String label, String value) async {
    final secret = value.trim();
    validate(secret);
    final name = label.trim();
    if (name.length > 60 ||
        name.isEmpty ||
        name.contains(secret) ||
        name.startsWith('gsk_')) {
      throw const FormatException('label');
    }
    final keys = await list();
    if (keys.length >= 12) throw const FormatException('count');
    for (final row in keys) {
      if (await vault.read(_secret(row.id)) == secret || row.name == name) {
        throw const ServiceFailure('duplicate_key');
      }
    }
    final key = (
      id: const Uuid().v4(),
      name: name,
      hint: secret.substring(secret.length - 4),
    );
    await vault.put(_secret(key.id), secret);
    await _store([...keys, key]);
    if (keys.isEmpty) {
      for (final role in GroqPurpose.values) {
        await select(role, key.id);
      }
    }
    return key;
  }

  Future<void> select(GroqPurpose role, String key) async {
    if (!(await list()).any((e) => e.id == key)) {
      throw const ServiceFailure('no_key');
    }
    await vault.put(_active(role), key);
  }

  Future<String?> selected(GroqPurpose role) => vault.read(_active(role));
  Future<String> get(GroqPurpose role, {String? key}) async {
    final id = key ?? await selected(role);
    if (id == null) throw const ServiceFailure('no_key');
    final value = await vault.read(_secret(id));
    if (value == null) throw const ServiceFailure('no_key');
    validate(value);
    return value;
  }

  Future<void> remove(String id) async {
    await vault.put(_secret(id), null);
    for (final role in GroqPurpose.values) {
      if (await selected(role) == id) await vault.put(_active(role), null);
    }
    await _store((await list()).where((e) => e.id != id).toList());
  }
}

class GroqApi {
  GroqApi(this.keys, this.client);
  final http.Client client;
  final GroqKeys keys;
  static Uri endpoint(String path) =>
      Uri.https('api.groq.com', '/openai/v1/$path');

  Future<List<String>> models({
    GroqPurpose purpose = GroqPurpose.chat,
    String? key,
    String? value,
  }) async {
    final secret = value ?? await keys.get(purpose, key: key);
    GroqKeys.validate(secret);
    final list = await requestJson(
      client,
      bearerRequest('GET', endpoint('models'), secret),
    );
    final data = list['data'];
    if (data is! List) throw const ServiceFailure('bad_response');
    final models = <String>{};
    for (final row in data) {
      if (row is! Map || row['active'] == false) continue;
      final id = row['id'];
      if (id is String && RegExp(r'^[a-zA-Z0-9_.:/-]{1,160}$').hasMatch(id)) {
        models.add(id);
      }
    }
    return models.toList()..sort();
  }

  Future<Map<String, String>> chatModels() async {
    final list = await models();
    // Exclude audio, moderation and compound models with built-in web tools.
    return {
      for (final id in list)
        if (!RegExp(
          'whisper|tts|guard|safeguard|orpheus|compound|embedding|moderation|prompt-guard|playai',
          caseSensitive: false,
        ).hasMatch(id))
          id: id,
    };
  }

  Future<String> transcribe(DocumentInput file, {required String model}) async {
    final ext = file.audioExtension;
    if (file.kind != DocumentKind.audio ||
        ext == null ||
        file.bytes.length < 32) {
      throw const ServiceFailure('audio');
    }
    if (!whisperModels.contains(model)) throw const ServiceFailure('model');
    final key = await keys.get(GroqPurpose.voice);
    final request =
        http.MultipartRequest('POST', endpoint('audio/transcriptions'))
          ..headers['Authorization'] = 'Bearer $key'
          ..fields.addAll({
            'model': model,
            'language': 'ru',
            'temperature': '0',
            'response_format': 'json',
          })
          ..files.add(
            http.MultipartFile.fromBytes(
              'file',
              file.bytes,
              filename: 'voice.$ext',
            ),
          );
    final response = await requestJson(
      client,
      request,
      limit: 128 * 1024,
      timeout: const Duration(seconds: 100),
    );
    final text = response['text'];
    if (text is! String || text.length > 12000) {
      throw const ServiceFailure('speech');
    }
    final result = cleanText(text);
    if (result.isEmpty) throw const ServiceFailure('speech');
    return result;
  }
}
