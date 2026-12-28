import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/secret_vault.dart';

import 'queries.dart';

/// A short-lived SQLite lease coordinates foreground actions and WorkManager
/// isolates without holding a database transaction during network access.
class CloudLock {
  CloudLock(this.db);
  final AppDB db;
  static const key = 'lease:cloud';
  static const lifetime = Duration(minutes: 12);
  String? _owner;
  Future<T> run<T>(Future<T> Function() task) async {
    final now = DateTime.now().toUtc();
    final owner = '${now.millisecondsSinceEpoch}:${newId()}';
    final rows = await db.writeSql(
      db.sfSettings,
      '''
      INSERT INTO sf_settings(name,setting) VALUES(?,?)
      ON CONFLICT(name) DO UPDATE SET setting=excluded.setting
      WHERE CAST(sf_settings.setting AS INTEGER) < ? OR CAST(sf_settings.setting AS INTEGER) > ?
    ''',
      [
        key,
        owner,
        now.subtract(lifetime).millisecondsSinceEpoch,
        now.add(lifetime).millisecondsSinceEpoch,
      ],
    );
    if (rows != 1) throw const ServiceFailure('busy');
    _owner = owner;
    try {
      return await task();
    } finally {
      await db.writeSql(
        db.sfSettings,
        'DELETE FROM sf_settings WHERE name=? AND setting=?',
        [key, owner],
      );
      _owner = null;
    }
  }

  Future<void> check() async {
    if (_owner == null || await db.option(key) != _owner) {
      throw const ServiceFailure('cancel');
    }
  }
}

class CloudLinks {
  CloudLinks(
    this.db, {
    this.google = const AndroidGoogleAccess(),
    this.vault = const DeviceVault(),
    this.jobs = const DeviceJobs(),
  });
  final AppDB db;
  final GoogleAccess google;
  final SecretVault vault;
  final FinanceJobs jobs;

  Future<SfSyncData?> link(String key) =>
      (db.select(db.sfSync)..where((t) => t.id.equals(key))).getSingleOrNull();
  Future<List<SfSyncData>> accounts(GoogleService service) async {
    final all = await db.select(db.sfSync).get();
    return all.where((s) => s.id.startsWith('${service.name}:')).toList();
  }

  Future<String?> email(String key) => vault.read('account.$key');

  Future<GoogleSession> open(
    GoogleService service, {
    String? key,
    bool interactive = false,
  }) async {
    final id = key == null ? null : await email(key);
    if (key != null && id == null && !interactive) {
      throw const ServiceFailure('reauthorize');
    }
    final grant = await google.grant(
      service,
      email: id,
      interactive: interactive,
    );
    final session = GoogleSession(google, service, grant);
    if (key != null && key != session.key) {
      throw const ServiceFailure('wrong_account');
    }
    return session;
  }

  Future<void> remember(GoogleSession session) =>
      vault.put('account.${session.key}', session.email);
  Future<void> updateJob(
    String key, {
    required bool enabled,
    required int frequency,
  }) async {
    if (frequency < 15 || frequency > 44640) {
      throw const FormatException('frequency');
    }
    if (enabled) {
      try {
        await jobs.schedule(key, frequency);
      } on Exception {
        await db.writeSql(
          db.sfSync,
          "UPDATE sf_sync SET enabled=0,last_error='schedule' WHERE id=?",
          [key],
        );
        throw const ServiceFailure('schedule');
      }
    }
    await db.writeSql(
      db.sfSync,
      '''UPDATE sf_sync SET frequency=?,enabled=?,
        last_error=CASE WHEN last_error='schedule' THEN NULL ELSE last_error END
        WHERE id=?''',
      [frequency, enabled, key],
    );
    if (!enabled) await _cancelDisabled(key);
  }

  /// Jobs already queued by Android always re-read SQLite on startup.
  /// Suppress scheduler errors only *after* disabling or removing the row.
  Future<void> _cancelDisabled(String key) async {
    try {
      await jobs.cancel(key);
    } on Exception {
      // A stale task will exit before opening Google or the backup password.
    }
  }

  Future<void> disconnect(String key, {bool revoke = false}) => CloudLock(db)
      .run(() async {
        final service = key.startsWith('gmail:')
            ? GoogleService.gmail
            : GoogleService.drive;
        final keys = <String>{key};
        if (revoke) {
          final id = await email(key);
          if (id == null) throw const ServiceFailure('reauthorize');
          await google.revoke(service, id);
          for (final s in GoogleService.values) {
            keys.add(googleKey(s, id));
          }
        }
        await db.transaction(() async {
          for (final value in keys) {
            await db.writeSql(db.sfSync, 'DELETE FROM sf_sync WHERE id=?', [
              value,
            ]);
          }
        });
        var incomplete = false;
        for (final value in keys) {
          await _cancelDisabled(value);
          for (final slot in [
            'account.$value',
            if (value.startsWith('drive:')) 'backup.$value',
          ]) {
            try {
              await vault.put(slot, null);
            } on Exception {
              incomplete = true;
            }
          }
        }
        if (incomplete) throw const ServiceFailure('local_clear');
      });
  static String errorCode(Object e) {
    if (e is ServiceFailure) {
      if (e.status == 429) return 'limit';
      if (e.status == 401) return 'reauthorize';
      if (e.status == 403) return 'permission';
      if (const {
        'wrong_account',
        'bad_response',
        'reauthorize',
        'cancel',
        'network',
        'google_setup',
        'local_clear',
        'google_auth',
        'permission',
        'too_large',
        'busy',
        'schedule',
        'account',
        'backup_password',
        'integrity',
      }.contains(e.code)) {
        return e.code;
      }
    }
    if (e is FormatException) return 'format';
    return 'network';
  }

  Future<void> error(String key, Object e) async {
    final code = errorCode(e);
    if (code == 'cancel' || code == 'busy') return;
    await db.writeSql(db.sfSync, 'UPDATE sf_sync SET last_error=? WHERE id=?', [
      code,
      key,
    ]);
  }
}
