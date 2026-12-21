import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/chat_service.dart';
import 'package:monekin/core/database/services/shocknight/history_service.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/queries.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/protected_file.dart';
import 'package:sqlite3/sqlite3.dart';

import 'database_fixture.dart';

Future<void> populate(AppDB db) async {
  await LedgerService(db).save(
    FinanceDraft(
      merchant: 'Важный чек',
      totalMinor: 150000,
      source: DraftSource.file,
      date: DateTime(2026, 1, 1, 11, 30),
      receipt: true,
      items: const [LineItem(name: 'Кофе', totalMinor: 150000)],
      payments: const [Payment('sf-card', 100000), Payment('sf-cash', 50000)],
    ),
  );
  await ChatHistory(db).ask(null, 'Моё личное сообщение');
  await db.customStatement(
    "INSERT INTO sf_sync(id,cursor,account_id) VALUES('gmail:example','marker','sf-card')",
  );
  await db.putOption('notForBackup', 'PRIVATE');
  await db.customStatement(
    "INSERT INTO sf_cards(id,account_id,label,suffix) VALUES('c1','sf-card','Зарплатная','1234')",
  );
}

void main() {
  // Two independent executors simulate migration to another phone.
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });
  tearDownAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = false;
  });
  late AppDB db;
  late HistoryService history;
  setUp(() async {
    db = await financeFixture();
    history = HistoryService(db);
  });
  tearDown(() async {
    await db.close();
  });
  test('full logical snapshot restores across devices and excludes grants and lock state', () async {
    await populate(db);
    final public = await history.snapshot();
    expect(utf8.decode(public.encode()), isNot(contains('личное сообщение')));
    final data = (await history.snapshot(chats: true)).encode();
    final str = utf8.decode(data);
    for (final value in [
      'marker',
      'gmail:example',
      'sf_sync',
      'userSettings',
      'PRIVATE',
      'appLock',
      'autoBackupEnabled',
    ]) {
      expect(str, isNot(contains(value)));
    }
    expect(str, contains('личное сообщение'));
    final parsed = HistoryData.decode(data);
    expect(parsed.payments, 2);
    expect(parsed.receipts, 1);
    expect(parsed.tables['transactions']!.first.containsKey('value'), false);
    final other = await financeFixture();
    addTearDown(other.close);
    await other.customStatement(
      "UPDATE userSettings SET settingValue='1' WHERE settingKey='appLock'",
    );
    final fresh = HistoryService(other);
    await fresh.replace(
      parsed,
      expected: (await fresh.snapshot(chats: true)).fingerprint,
    );
    expect((await fresh.snapshot(chats: true)).fingerprint, parsed.fingerprint);
    expect(
      (await other.firstRow(
        "SELECT settingValue FROM userSettings WHERE settingKey='appLock'",
      ))!.data.values.single,
      '1',
    );
    expect((await ChatHistory(other).list()).length, 1);
    expect((await other.select(other.sfCards).get()).single.suffix, '1234');
    expect((await other.select(other.sfSync).get()), isEmpty);
    await fresh.check();
  });
  test('roll back FK errors, mismatched totals, unexpected columns or stale preview', () async {
    await populate(db);
    final original = await history.snapshot(chats: true);
    final expected = original.fingerprint;
    for (final mutate in <void Function(HistoryTables)>[
      (tables) => tables['transactions']!.first['accountID'] = 'missing',
      (tables) => tables['sf_receipts']!.first['total_minor'] = 10000,
      (tables) => tables['transactions']!.first['valueMinor'] = '0.01',
      (tables) => tables['sf_items']!.first['allocated_minor'] = 149999,
      (tables) => tables['sf_items']!.first['total_minor'] = 0,
      (tables) => tables['sf_ledger']!.clear(),
      (tables) => tables['sf_receipts']!.first['refund'] = 1,
      (tables) => tables['sf_ledger']!.first['refund_of'] =
          tables['transactions']!.first['id'],
      (tables) => tables['transactions']!.first['accountID'] =
          tables['transactions']!.last['accountID'],
      (tables) => tables['categories']!.first['parentCategoryID'] =
          tables['categories']!.first['id'],
      (tables) => tables['userSettings'] = [],
      (tables) => tables['transactions']!.first['bad sql'] = true,
      (tables) => tables['transactions']!.first['date'] = 'not a date',
    ]) {
      final snapshot = HistoryData.decode(original.encode());
      mutate(snapshot.tables);
      await expectLater(
        history.replace(snapshot, expected: expected),
        throwsA(anything),
      );
      expect((await history.snapshot(chats: true)).fingerprint, expected);
      expect((await db.select(db.sfSync).get()).single.cursor, 'marker');
    }
    await ChatHistory(db).ask(null, 'Еще один диалог');
    await expectLater(
      history.replace(original, expected: expected),
      throwsFormatException,
    );
    expect(await ChatHistory(db).list(), hasLength(2));
  });
  test('checksums and format version are mandatory, JSON never grants cloud access', () async {
    final bytes = (await history.snapshot()).encode();
    final base = jsonDecode(utf8.decode(bytes)) as Map;
    expect(
      () =>
          HistoryData.decode(utf8.encode(jsonEncode({...base, 'version': 20}))),
      throwsFormatException,
    );
    expect(
      () =>
          HistoryData.decode(utf8.encode(jsonEncode({...base, 'chats': true}))),
      throwsFormatException,
    );
    expect(
      () => HistoryData.decode(utf8.encode('{"format":"shocknight.history"}')),
      throwsFormatException,
    );
  });
  test('all records in the v15 upstream sample can be round-tripped', () async {
    final dir = Directory.systemTemp.createTempSync('sn_backup');
    final f = File('assets/sql/samples/v15_sample.db')
        .copySync('${dir.path}/test.db');
    final sqlite = sqlite3.open(f.path);
    sqlite.execute('PRAGMA user_version=15');
    sqlite.close();
    final old = AppDB.forTesting(NativeDatabase(f));
    addTearDown(() async {
      await old.close();
      dir.deleteSync(recursive: true);
    });
    final src = await HistoryService(old).snapshot();
    expect(src.payments, 292);
    await history.replace(
      HistoryData.decode(src.encode()),
      expected: (await history.snapshot()).fingerprint,
    );
    final restored = await history.snapshot();
    expect(restored.currency, src.currency);
    for (final table in src.names) {
      final orig = src.tables[table]!, copy = restored.tables[table]!;
      expect(copy.length, orig.length, reason: table);
      for (final (i, row) in copy.indexed) {
        expect(row, orig[i], reason: '$table $i');
      }
    }
    expect(restored.fingerprint, src.fingerprint);
  });
  test('AES-GCM, real KDF, wrong password and tamper rejection', () async {
    const password = 'пример-длинный-пароль-79';
    await populate(db);
    final plain = (await history.snapshot(chats: true)).encode();
    final box = await ProtectedFile.seal(plain, password);
    expect(ProtectedFile.supported(box), true);
    expect(
      utf8.decode(box, allowMalformed: true),
      isNot(contains('Важный чек')),
    );
    expect(await ProtectedFile.open(box, password), plain);
    final wrong = throwsA(isA<ServiceFailure>());
    await expectLater(ProtectedFile.open(box, 'ошибка-стойкого-пароля'), wrong);
    final modified = Uint8List.fromList(box);
    modified[100] ^= 1;
    await expectLater(ProtectedFile.open(modified, password), wrong);
    expect(() => ProtectedFile.open(Uint8List(48), password), wrong);
    expect(ProtectedFile.validPassword('123'), false);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
