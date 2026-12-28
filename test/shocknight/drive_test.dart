import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/backup_service.dart';
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/queries.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/drive_api.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/protected_file.dart';

import 'database_fixture.dart';
import 'google_fixture.dart';
import 'history_test.dart' show populate;
import 'memory_vault.dart';

void main() {
  late AppDB db;
  late FakeGoogle google;
  late MemoryJobs jobs;
  late MemoryVault vault;
  late CloudLinks links;
  late BackupService backup;
  late Map<String, dynamic> metadata;
  late Directory dir;
  late String id;
  String location = '';
  final entries = <Map<String, dynamic>>[];
  final files = <String, Uint8List>{};
  final sent = <http.Request>[];
  const password = 'пример-для-тестирования-125';
  late http.Client client;
  http.Response ok(Object v) =>
      http.Response.bytes(utf8.encode(jsonEncode(v)), 200);
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('sn_restore');
    db = await financeFixture();
    google = FakeGoogle();
    vault = MemoryVault();
    jobs = MemoryJobs();
    links = CloudLinks(db, google: google, vault: vault, jobs: jobs);
    files.clear();
    sent.clear();
    entries.clear();
    location = 'https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=abc';
    client = MockClient((req) async {
      sent.add(req);
      expect(req.followRedirects, isFalse);
      expect(req.url.host, 'www.googleapis.com');
      expect(req.headers['Authorization'], startsWith('Bearer test-'));
      if (req.method == 'POST') {
        metadata =
            jsonDecode(utf8.decode(req.bodyBytes)) as Map<String, dynamic>;
        expect(metadata['parents'], ['appDataFolder']);
        return http.Response('', 200, headers: {'location': location});
      }
      if (req.method == 'PUT') {
        expect(ProtectedFile.supported(req.bodyBytes), true);
        final id = 'file${files.length}';
        files[id] = req.bodyBytes;
        final row = {
          'id': id,
          'size': '${req.bodyBytes.length}',
          'createdTime': DateTime.utc(
            2026,
            1,
            entries.length + 1,
          ).toIso8601String(),
          'sha256Checksum': digestBytes(req.bodyBytes),
          'appProperties': metadata['appProperties'],
        };
        entries.add(row);
        return ok(row);
      }
      if (req.url.queryParameters['alt'] == 'media') {
        return http.Response.bytes(files[req.url.pathSegments.last]!, 200);
      }
      expect(req.url.queryParameters['spaces'], 'appDataFolder');
      return ok({'files': entries});
    });
    backup = BackupService(
      links,
      client: client,
      recovery: RecoveryFile(db, vault, directory: dir),
    );
    id = await backup.connect();
  });
  tearDown(() async {
    backup.close();
    await db.close();
    dir.deleteSync(recursive: true);
  });
  test('Drive-only grant, encrypted version lifecycle, restoration and safety snapshot', () async {
    await populate(db);
    final original = await backup.history.snapshot(chats: true);
    await backup.automatic(id, enabled: true, password: password);
    expect(jobs.scheduled[id], 1440);
    expect(await vault.read('backup.$id'), password);
    final first = await backup.backup(id, background: true);
    expect((await links.link(id))!.lastSuccess, isNotNull);
    expect(first.sha256, digestBytes(files[first.id]!));
    expect(
      utf8.decode(files[first.id]!, allowMalformed: true),
      isNot(contains('Важный чек')),
    );
    expect(jsonEncode(metadata), isNot(contains(password)));
    await db.customStatement(
      "UPDATE accounts SET name='Новый счёт' WHERE id='sf-card'",
    );
    final newer = await backup.history.snapshot(chats: true);
    final second = await backup.backup(id);
    expect(second.id, isNot(first.id));
    expect((await backup.versions(id)).map((e) => e.id), [second.id, first.id]);
    final fetched = await backup.fetch(id, first);
    final restored = await BackupService.unlock(fetched, password);
    expect(restored.fingerprint, original.fingerprint);
    await backup.restore(restored, expected: newer.fingerprint);
    expect(
      (await backup.history.snapshot(chats: true)).fingerprint,
      original.fingerprint,
    );
    expect((await backup.recovery.read()).fingerprint, newer.fingerprint);
    expect((await links.link(id))!.enabled, 0);
    expect((await links.link('gmail:example'))!.accountId, isNull);
    expect(jobs.scheduled, isEmpty);
    expect(await vault.read('backup.$id'), isNull);
    expect(google.grants, everyElement(GoogleService.drive));
    await backup.recovery.remove();
    expect(await backup.recovery.available(), false);
  }, timeout: const Timeout(Duration(minutes: 4)));
  test('disabled jobs and no saved password cannot send a backup', () async {
    final before = sent.length;
    await expectLater(
      backup.backup(id, background: true),
      throwsA(isA<ServiceFailure>()),
    );
    await expectLater(backup.backup(id), throwsA(isA<ServiceFailure>()));
    expect(sent.length, before);
    expect((await links.link(id))!.lastSuccess, isNull);
    expect((await links.link(id))!.lastError, 'backup_password');
    expect(await db.option(CloudLock.key), isNull);
    await backup.automatic(
      id,
      enabled: true,
      password: password,
      minutes: 4320,
    );
    expect(jobs.scheduled[id], 4320);
    await backup.automatic(id, enabled: false);
    expect(jobs.scheduled, isEmpty);
    expect(await vault.read('backup.$id'), isNull);
  });
  test(
    'refuse cross-host upload, plaintext, bad digest and wrong account',
    () async {
      final session = await links.open(GoogleService.drive, key: id);
      final api = DriveApi(session, client);
      await expectLater(
        api.create(Uint8List(500)),
        throwsA(isA<ServiceFailure>()),
      );
      final fake = Uint8List.fromList([
        ...ascii.encode('SNFINBK1'),
        ...List.filled(700, 0),
      ]);
      location = 'https://example.test/upload/drive/v3/files?upload_id=test&uploadType=resumable';
      await expectLater(api.create(fake), throwsA(isA<ServiceFailure>()));
      expect(sent.where((r) => r.method == 'PUT'), isEmpty);
      files['id'] = fake;
      await expectLater(
        api.download((
          id: 'id',
          created: DateTime.now(),
          bytes: fake.length,
          sha256: 'bad',
        )),
        throwsA(isA<ServiceFailure>()),
      );
      await expectLater(
        backup.versions('gmail:example'),
        throwsA(isA<ServiceFailure>()),
      );
      await links.disconnect(id, revoke: true);
      expect(google.revokeCalls, [google.account]);
      expect(await vault.read('account.$id'), isNull);
    },
  );
}
