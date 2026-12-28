import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/services/shocknight/drive_api.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/protected_file.dart';
import 'package:monekin/core/services/shocknight/secret_vault.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'cloud_links.dart';
import 'history_service.dart';
import 'queries.dart';

Future<Uint8List> _encode(HistoryData history) => Isolate.run(history.encode);
Future<HistoryData> readHistory(Uint8List data) =>
    Isolate.run(() => HistoryData.decode(data));

/// Last pre-restore snapshot, encrypted with a dedicated random password
/// protected by the Android Keystore. It is never a substitute for a backup
/// whose password is known to the user on a different device.
class RecoveryFile {
  RecoveryFile(this.db, this.vault, {this.directory});
  final AppDB db;
  final Directory? directory;
  final SecretVault vault;
  static const _active = 'recovery.active';

  // An absent marker denotes the original 1.0.0/1.0.1 safety file.
  Future<bool> _current() async => switch (await db.option(_active)) {
    null || 'a' => false,
    'b' => true,
    _ => throw const ServiceFailure('integrity'),
  };
  String _key(bool second) =>
      second ? 'recovery.b.password' : 'recovery.password';
  Future<File> _file(bool second) async => File(
    path.join(
      (directory ?? await getApplicationSupportDirectory()).path,
      second ? 'before-restore-b.snb' : 'before-restore.snb',
    ),
  );

  Future<bool> available() async {
    final current = await _current();
    return await (await _file(current)).exists() &&
        await vault.read(_key(current)) != null;
  }

  /// Prepare the *inactive* encrypted file first. The pointer changes in the
  /// same SQLite transaction as the restored data. An invalid archive, stale
  /// preview, failed write or process death cannot replace the last undo.
  Future<void> _protect(
    HistoryData history,
    Future<void> Function() change,
  ) async {
    final previous = await _current(), next = !previous;
    final random = Random.secure();
    final password = base64Url.encode(
      List.generate(32, (_) => random.nextInt(256)),
    );
    final clear = await _encode(history);
    late final Uint8List cipher;
    try {
      cipher = await ProtectedFile.seal(clear, password);
    } finally {
      clear.fillRange(0, clear.length, 0);
    }
    final target = await _file(next);
    try {
      await target.writeAsBytes(cipher, flush: true);
      if ((await sha256.bind(target.openRead()).first).toString() !=
          sha256.convert(cipher).toString()) {
        throw const ServiceFailure('integrity');
      }
      await vault.put(_key(next), password);
      if (await vault.read(_key(next)) != password) {
        throw const ServiceFailure('integrity');
      }
      await db.transaction(() async {
        if (previous != await _current()) {
          throw const FormatException('changed');
        }
        await change();
        await db.putOption(_active, next ? 'b' : 'a');
      });
    } finally {
      // Only remove the unreferenced slot. If SQLite is unavailable after a
      // crash, both encrypted files can safely remain until the next attempt.
      try {
        await _discard(!await _current());
      } on Exception {
        // Never report a committed restore as failed due to file cleanup.
      }
    }
  }

  Future<HistoryData> read() async {
    final current = await _current();
    final password = await vault.read(_key(current));
    final file = await _file(current);
    if (password == null ||
        !await file.exists() ||
        await file.length() > ProtectedFile.maxSize) {
      throw const ServiceFailure('integrity');
    }
    return BackupService.unlock(await file.readAsBytes(), password);
  }

  Future<void> _discard(bool second) async {
    await vault.put(_key(second), null);
    final file = await _file(second);
    for (final f in [file, File('${file.path}.tmp')]) {
      if (await f.exists()) await f.delete();
    }
  }

  Future<void> remove() async {
    await _discard(true);
    await _discard(false);
    await db.putOption(_active, null);
  }
}

class BackupService {
  BackupService(this.links, {http.Client? client, RecoveryFile? recovery})
    : client = client ?? http.Client(),
      recovery = recovery ?? RecoveryFile(links.db, links.vault);
  final CloudLinks links;
  final http.Client client;
  final RecoveryFile recovery;
  AppDB get db => links.db;
  HistoryService get history => HistoryService(db);
  static const localStamp = 'backup.local.date';
  void close() => client.close();
  Future<Uint8List> encrypted(String password) async {
    if (!ProtectedFile.validPassword(password)) {
      throw const ServiceFailure('backup_password');
    }
    final snapshot = await db.transaction(() async {
      await history.check();
      return history.snapshot(chats: true);
    });
    final data = await _encode(snapshot);
    try {
      return await ProtectedFile.seal(data, password);
    } finally {
      data.fillRange(0, data.length, 0);
    }
  }

  static Future<HistoryData> unlock(
    Uint8List encrypted,
    String password,
  ) async {
    final data = await ProtectedFile.open(encrypted, password);
    try {
      return await readHistory(data);
    } finally {
      data.fillRange(0, data.length, 0);
    }
  }

  /// Save a private rollback point before changing live records. Keep
  /// all cloud jobs disabled until the restored history has been reviewed.
  Future<void> restore(HistoryData data, {required String expected}) =>
      CloudLock(db).run(() async {
        if (data.schema != db.schemaVersion) {
          throw const FormatException('history_version');
        }
        final before = await history.snapshot(chats: data.chats);
        if (before.fingerprint != expected) {
          throw const FormatException('changed');
        }
        await recovery._protect(
          before,
          () => history.replace(data, expected: expected),
        );
        for (final s in await db.select(db.sfSync).get()) {
          try {
            await links.jobs.cancel(s.id);
          } on Exception {
            // SQLite already disabled the task. Still forget the password.
          }
          if (s.id.startsWith('drive:')) {
            try {
              await links.vault.put('backup.${s.id}', null);
            } on Exception {
              // Failed Keystore access cannot re-enable a disabled schedule.
            }
          }
        }
      });

  Future<String> connect({String? key}) => CloudLock(db).run(() async {
    final session = await links.open(
      GoogleService.drive,
      key: key,
      interactive: true,
    );
    await DriveApi(session, client).list();
    await links.remember(session);
    await db.writeSql(
      db.sfSync,
      '''INSERT INTO sf_sync(id,frequency) VALUES(?,1440)
      ON CONFLICT(id) DO UPDATE SET last_error=NULL''',
      [session.key],
    );
    return session.key;
  });
  Future<T> _using<T>(
    String key,
    Future<T> Function(DriveApi, CloudLock) task, {
    bool background = false,
    bool interactive = false,
  }) async {
    if (!key.startsWith('drive:')) throw const ServiceFailure('wrong_account');
    final lock = CloudLock(db);
    return lock.run(() async {
      try {
        final row = await links.link(key);
        if (row == null || background && row.enabled == 0) {
          throw const ServiceFailure('cancel');
        }
        final session = await links.open(
          GoogleService.drive,
          key: key,
          interactive: interactive,
        );
        return await task(DriveApi(session, client), lock);
      } catch (e) {
        await links.error(key, e);
        rethrow;
      }
    });
  }

  Future<List<DriveVersion>> versions(String key) =>
      _using(key, (api, _) => api.list(), interactive: true);
  Future<Uint8List> fetch(String key, DriveVersion version) =>
      _using(key, (api, _) => api.download(version), interactive: true);

  Future<void> automatic(
    String key, {
    required bool enabled,
    int minutes = 1440,
    String? password,
  }) => CloudLock(db).run(() async {
    if (!key.startsWith('drive:') || await links.link(key) == null) {
      throw const ServiceFailure('wrong_account');
    }
    if (![720, 1440, 4320, 10080, 43200].contains(minutes)) {
      throw const FormatException('frequency');
    }
    final slot = 'backup.$key';
    if (!enabled) {
      await links.updateJob(key, enabled: false, frequency: minutes);
      await links.vault.put(slot, null);
      return;
    }
    final current = await links.vault.read(slot);
    final pass = password ?? current;
    if (pass == null || !ProtectedFile.validPassword(pass)) {
      throw const ServiceFailure('backup_password');
    }
    await links.vault.put(slot, pass);
    try {
      await links.updateJob(key, enabled: true, frequency: minutes);
    } catch (_) {
      await links.vault.put(slot, current);
      rethrow;
    }
  });

  /// A successful upload creates a new immutable version. There is no
  /// replacement, deletion or multi-device conflict resolution.
  Future<DriveVersion> backup(
    String key, {
    String? password,
    bool background = false,
  }) => _using(
    key,
    (api, lock) async {
      final pass = password ?? await links.vault.read('backup.$key');
      if (pass == null) throw const ServiceFailure('backup_password');
      final file = await encrypted(pass);
      await lock.check();
      final uploaded = await api.create(file);
      await lock.check();
      await db.writeSql(
        db.sfSync,
        'UPDATE sf_sync SET last_success=?,last_error=NULL WHERE id=?',
        [utcNow(), key],
      );
      return uploaded;
    },
    background: background,
    interactive: !background,
  );
}
