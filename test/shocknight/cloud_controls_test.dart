import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/backup_service.dart';
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/gmail_sync.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';
import 'package:monekin/core/services/shocknight/network.dart';

import 'database_fixture.dart';
import 'google_fixture.dart';
import 'memory_vault.dart';

class _Scheduler extends MemoryJobs {
  final cancelled = <String>[];
  bool unavailable = false;

  @override
  Future<void> cancel(String key) async {
    cancelled.add(key);
    throw const ServiceFailure('schedule');
  }

  @override
  Future<void> schedule(String key, int minutes) async {
    if (unavailable) throw const ServiceFailure('schedule');
    await super.schedule(key, minutes);
  }
}

class _Vault extends MemoryVault {
  String? locked;
  @override
  Future<void> put(String name, String? value) async {
    if (name == locked) throw const ServiceFailure('vault_error');
    return super.put(name, value);
  }

  @override
  Future<String?> read(String name) async {
    if (name == locked) throw const ServiceFailure('vault_error');
    return super.read(name);
  }
}

void main() {
  late AppDB db;
  late FakeGoogle google;
  late _Vault vault;
  late _Scheduler jobs;
  late CloudLinks links;
  late String mail, drive;
  late GmailSync gmail;
  late BackupService backup;

  setUp(() async {
    db = await financeFixture();
    jobs = _Scheduler();
    google = FakeGoogle();
    vault = _Vault();
    links = CloudLinks(db, vault: vault, google: google, jobs: jobs);
    gmail = GmailSync(links);
    backup = BackupService(links);
    mail = googleKey(GoogleService.gmail, google.account);
    drive = googleKey(GoogleService.drive, google.account);
    for (final key in [mail, drive]) {
      await db.customStatement(
        "INSERT INTO sf_sync(id,account_id,cursor,frequency,enabled) VALUES(?,'sf-card','42',60,1)",
        [key],
      );
      await vault.put('account.$key', google.account);
    }
    await vault.put('backup.$drive', 'synthetic password');
  });
  tearDown(() async {
    gmail.close();
    backup.close();
    await db.close();
  });
  test('local background switches take effect offline even if WorkManager is unavailable', () async {
    google.authorized = false;
    await gmail.setAutomatic(mail, enabled: false);
    await backup.automatic(drive, enabled: false);
    expect(jobs.cancelled, [mail, drive]);
    expect((await links.link(mail))!.cursor, '42');
    for (final key in [mail, drive]) {
      expect((await links.link(key))!.enabled, 0);
    }
    await expectLater(
      gmail.refresh(mail, background: true),
      throwsA(isA<ServiceFailure>()),
    );
    await expectLater(
      backup.backup(drive, background: true),
      throwsA(isA<ServiceFailure>()),
    );
    expect(google.grants, isEmpty);
    expect(await vault.read('backup.$drive'), isNull);
    await gmail.setAutomatic(mail, enabled: true);
    expect((await links.link(mail))!.enabled, 1);
    expect(jobs.scheduled[mail], 60);
    expect(google.grants, isEmpty);
  });
  test(
    'a failed reschedule never advances the cursor or leaves an enabled flag',
    () async {
      jobs.unavailable = true;
      await expectLater(
        gmail.setAutomatic(mail, enabled: true),
        throwsA(isA<ServiceFailure>()),
      );
      final failure = (await links.link(mail))!;
      expect(failure.lastError, 'schedule');
      expect(failure.enabled, 0);
      expect(failure.cursor, '42');
      jobs.unavailable = false;
      await gmail.setAutomatic(mail, enabled: true);
      expect((await links.link(mail))!.lastError, isNull);
      await db.customStatement(
        "UPDATE sf_sync SET last_error='reauthorize' WHERE id=?",
        [mail],
      );
      await gmail.setAutomatic(mail, enabled: false);
      expect((await links.link(mail))!.lastError, 'reauthorize');
    },
  );
  test('revocation detaches both services even if cancelling either native task fails', () async {
    await links.disconnect(mail, revoke: true);
    expect(google.revokeCalls, [google.account]);
    expect(await db.select(db.sfSync).get(), isEmpty);
    expect(jobs.cancelled.toSet(), {mail, drive});
    expect(vault.values, isEmpty);
  });
  test('local disconnect is independent of access to the saved email and never revokes Google', () async {
    vault.locked = 'account.$drive';
    await expectLater(
      links.disconnect(drive),
      throwsA(
        isA<ServiceFailure>().having((e) => e.code, 'code', 'local_clear'),
      ),
    );
    expect(await links.link(drive), isNull);
    expect(await links.link(mail), isNotNull);
    expect(await vault.read('backup.$drive'), isNull);
    expect(google.revokeCalls, isEmpty);
    expect(google.grants, isEmpty);
  });
}
