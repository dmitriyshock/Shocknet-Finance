import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/backup_service.dart';
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/queries.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/protected_file.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'database_fixture.dart';
import 'google_fixture.dart';
import 'history_test.dart' show populate;
import 'memory_vault.dart';

class _InterruptedScheduler extends MemoryJobs {
  @override
  Future<void> cancel(String key) async =>
      throw const ServiceFailure('schedule');
}

class _UnavailableVault extends MemoryVault {
  @override
  Future<void> put(String name, String? value) async {
    if (name == 'recovery.b.password' && value != null) {
      throw const ServiceFailure('vault_error');
    }
    await super.put(name, value);
  }
}

void main() {
  late Directory dir;
  late AppDB db;

  setUp(() async {
    db = await financeFixture();
    dir = Directory.systemTemp.createTempSync('sn_undo_atomic');
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('a failed last SQLite write preserves 1.0.1 undo and live rows. Success rotates slots durably', () async {
    final vault = MemoryVault();
    final jobs = _InterruptedScheduler();
    final links = CloudLinks(
      db,
      vault: vault,
      google: FakeGoogle(),
      jobs: jobs,
    );
    final backup = BackupService(
      links,
      recovery: RecoveryFile(db, vault, directory: dir),
    );
    addTearDown(backup.close);
    final old = await backup.history.snapshot(chats: true);
    final legacy = File('${dir.path}/before-restore.snb');
    const legacySecret = 'test-fixture-for-legacy-undo';
    final encoded = await ProtectedFile.seal(old.encode(), legacySecret);
    await legacy.writeAsBytes(encoded, flush: true);
    await vault.put('recovery.password', legacySecret);
    expect(await backup.recovery.available(), isTrue);
    await populate(db);
    final live = await backup.history.snapshot(chats: true);
    final drive = googleKey(GoogleService.drive, 'example@invalid.example');
    await db.customStatement('INSERT INTO sf_sync(id,enabled) VALUES(?,1)', [
      drive,
    ]);
    await vault.put('backup.$drive', 'synthetic backup secret');
    await db.customStatement("""
      CREATE TRIGGER reject_pointer BEFORE INSERT ON sf_settings
      WHEN NEW.name='recovery.active'
      BEGIN SELECT RAISE(ABORT, 'test failure after replacing history'); END
    """);
    await expectLater(
      backup.restore(old, expected: live.fingerprint),
      throwsA(isA<SqliteException>()),
    );
    expect(
      (await backup.history.snapshot(chats: true)).fingerprint,
      live.fingerprint,
    );
    expect(await db.option('recovery.active'), isNull);
    expect((await links.link(drive))!.enabled, 1);
    expect(await vault.read('backup.$drive'), isNotNull);
    expect(await legacy.readAsBytes(), encoded);
    expect((await backup.recovery.read()).fingerprint, old.fingerprint);
    expect(dir.listSync(), hasLength(1));

    await db.customStatement('DROP TRIGGER reject_pointer');
    await backup.restore(old, expected: live.fingerprint);
    expect(
      (await backup.history.snapshot(chats: true)).fingerprint,
      old.fingerprint,
    );
    expect(await db.option('recovery.active'), 'b');
    expect((await links.link(drive))!.enabled, 0);
    expect(await vault.read('backup.$drive'), isNull);
    expect(await vault.read('recovery.password'), isNull);
    expect(await legacy.exists(), false);
    expect(dir.listSync(), hasLength(1));
    final reopened = RecoveryFile(db, vault, directory: dir);
    final undo = await reopened.read();
    expect(undo.fingerprint, live.fingerprint);

    await backup.restore(undo, expected: old.fingerprint);
    expect(
      (await backup.history.snapshot(chats: true)).fingerprint,
      live.fingerprint,
    );
    expect(await db.option('recovery.active'), 'a');
    expect((await reopened.read()).fingerprint, old.fingerprint);
    expect(await vault.read('recovery.b.password'), isNull);
    await reopened.remove();
    expect(await db.option('recovery.active'), isNull);
    expect(dir.listSync(), isEmpty);
    expect(await vault.read('recovery.password'), isNull);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('refuse a restore when Android cannot retain the encrypted rollback credential', () async {
    final vault = _UnavailableVault();
    final links = CloudLinks(
      db,
      vault: vault,
      google: FakeGoogle(),
      jobs: MemoryJobs(),
    );
    final backup = BackupService(
      links,
      recovery: RecoveryFile(db, vault, directory: dir),
    );
    addTearDown(backup.close);
    final empty = await backup.history.snapshot();
    await populate(db);
    final active = await backup.history.snapshot();
    await expectLater(
      backup.restore(empty, expected: active.fingerprint),
      throwsA(isA<ServiceFailure>()),
    );
    expect((await backup.history.snapshot()).fingerprint, active.fingerprint);
    expect(await backup.recovery.available(), false);
    expect(dir.listSync(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
