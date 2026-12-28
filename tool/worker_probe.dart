// Separate entry point for the disposable Android emulator only. Never used
// in the installed app, an Actions release artifact or the owner's database.
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/app-data/app_data_service.dart';
import 'package:monekin/core/database/services/shocknight/background.dart';
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/queries.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';

const _database = 'worker-probe.db';
const _sentinel = 'probe:schedule';
const _slot = 'probe.keystore';

@pragma('vm:entry-point')
Future<void> financeWorker() => runFinanceJob();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final status = ValueNotifier<String>('PROBE_STARTING');
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: ValueListenableBuilder<String>(
          valueListenable: status,
          builder: (context, message, child) => Text(
            message,
            style: const TextStyle(fontSize: 16, color: Color(0xff125a44)),
          ),
        ),
      ),
    ),
  );
  if (!kDebugMode ||
      const String.fromEnvironment('MONEKIN_DB_NAME') != _database) {
    status.value = 'PROBE_CONFIGURATION_ERROR';
    return;
  }
  try {
    await UserSettingService.instance.initializeGlobalStateMap();
    await AppDataService.instance.initializeGlobalStateMap();
    final db = AppDB.instance;
    if (db.dbName != _database) throw StateError('db');
    final links = CloudLinks(db);
    final gmail = googleKey(GoogleService.gmail, 'mail@invalid.example');
    final drive = googleKey(GoogleService.drive, 'backup@invalid.example');
    final cancelled = googleKey(GoogleService.gmail, 'removed@invalid.example');
    if (await db.option(_sentinel) == null) {
      // No configured email or credentials. Each background job must stop
      // before authorization, persist a reason and release its SQLite lease.
      for (final (key, interval) in [
        (gmail, 15),
        (drive, 17),
        (cancelled, 15),
      ]) {
        await db.writeSql(
          db.sfSync,
          'INSERT INTO sf_sync(id,account_id) VALUES(?,?)',
          [key, key == drive ? null : 'sf-card'],
        );
        await links.updateJob(key, enabled: true, frequency: interval);
      }
      // Cancel in the actual Android scheduler only. The row stays enabled so
      // a missed cancellation would be visible as an unexpected third error.
      await links.jobs.cancel(cancelled);
      await links.vault.put(_slot, 'worker-check-only');
      await db.putOption(_sentinel, 'started');
      status.value = 'PROBE_SCHEDULED';
      return;
    }
    for (var attempt = 0; attempt < 180; attempt++) {
      final mail = await links.link(gmail);
      final backup = await links.link(drive);
      final removed = await links.link(cancelled);
      if (mail == null ||
          backup == null ||
          removed == null ||
          mail.frequency != 15 ||
          backup.frequency != 17 ||
          removed.lastError != null ||
          removed.lastSuccess != null ||
          mail.lastSuccess != null ||
          backup.lastSuccess != null ||
          await links.vault.read(_slot) != 'worker-check-only' ||
          (await db.rows('SELECT id FROM transactions LIMIT 1')).isNotEmpty) {
        status.value = 'PROBE_INTEGRITY_ERROR';
        return;
      }
      final results = [mail.lastError, backup.lastError];
      if (results.any((v) => v != null && v != 'reauthorize')) {
        status.value = 'PROBE_UNEXPECTED_ERROR';
        return;
      }
      if (!results.contains(null) && await db.option(CloudLock.key) == null) {
        await links.jobs.cancelAll();
        await links.vault.put(_slot, null);
        status.value = 'PROBE_CONFIRMED';
        return;
      }
      status.value = mail.lastError != null
          ? 'PROBE_MAIL_DONE'
          : backup.lastError != null
          ? 'PROBE_BACKUP_DONE'
          : 'PROBE_WAITING';
      await Future<void>.delayed(const Duration(seconds: 3));
    }
    status.value = 'PROBE_TIMEOUT';
  } catch (_) {
    status.value = 'PROBE_FAILED';
  }
}
