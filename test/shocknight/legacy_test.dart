import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/history_service.dart';
import 'package:monekin/core/database/services/shocknight/legacy_import.dart';
import 'package:sqlite3/sqlite3.dart';

import 'database_fixture.dart';

void main() {
  late AppDB db;
  final schemas = File('assets/sql/legacy_schemas.json').readAsStringSync();
  final migrations = {
    for (int i = 5; i <= 15; i++)
      i: File('assets/sql/migrations/v$i.sql').readAsStringSync(),
  };
  setUp(() async {
    db = await financeFixture();
  });
  tearDown(() async {
    await db.close();
  });
  for (int version = 4; version <= 15; version++) {
    test(
      'restore original Monekin sample schema $version into a fresh application',
      () async {
        final service = HistoryService(db);
        final bytes = File('assets/sql/samples/v${version}_sample.db')
            .readAsBytesSync();
        final data = LegacyImport.convert(
          bytes,
          await service.columns(chats: true),
          schemas,
          migrations,
        );
        expect(data.payments, greaterThanOrEqualTo(version >= 14 ? 292 : 5));
        await service.replace(
          data,
          expected: (await service.snapshot(chats: data.chats)).fingerprint,
        );
        expect(
          await db.select(db.transactions).get(),
          hasLength(data.payments),
        );
        await service.check();
      },
    );
  }
  test('an untrusted schema cannot bring along triggers or overwrite local data', () async {
    final path = Directory.systemTemp.createTempSync('sn-unsafe');
    addTearDown(() => path.deleteSync(recursive: true));
    final file = File('assets/sql/samples/v14_sample.db')
        .copySync('${path.path}/input.db');
    final src = sqlite3.open(file.path);
    src.execute(
      'CREATE TRIGGER unwanted BEFORE INSERT ON currencies BEGIN SELECT 1; END',
    );
    src.close();
    final service = HistoryService(db);
    final fields = await service.columns(chats: true);
    expect(
      () => LegacyImport.convert(
        file.readAsBytesSync(),
        fields,
        schemas,
        migrations,
      ),
      throwsFormatException,
    );
    expect(await db.select(db.transactions).get(), isEmpty);
  });
}
