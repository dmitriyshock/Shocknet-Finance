import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('decimal parsing, exact totals and integer distributions', () {
    expect(MinorUnits.parse('1 234,56 ₽'), 123456);
    expect(MinorUnits.parse('-12.005', digits: 3), -12005);
    expect(MinorUnits.fromMajor(1.005, 100), 101);
    expect(MinorUnits.fromMajor(-1.005, 100), -101);
    expect(MinorUnits.scale(0), 1);
    expect(MinorUnits.decimal(12, digits: 0), '12');
    expect(MinorUnits.rub(100000012), '1 000 000,12 ₽');
    expect(MinorUnits.rub(-65000), '−650 ₽');
    expect(MinorUnits.sum(List.filled(10000, MinorUnits.parse('0.01'))), 10000);
    expect(MinorUnits.allocate(100, [1, 1, 1]), [34, 33, 33]);
    expect(MinorUnits.allocate(250000, [200000, 50000]), [200000, 50000]);
    expect(MinorUnits.allocate(299, [0, 3, 7]), [0, 90, 209]);
    expect(MinorUnits.ratio(999, 1, 2), 500);
    expect(MinorUnits.ratio(-999, 1, 2), -500);
    for (final invalid in [
      '',
      '23,1.3',
      '1.001',
      'NaN',
      'INF',
      '2e4',
      '9223372036854775807',
    ]) {
      expect(() => MinorUnits.parse(invalid), throwsFormatException);
    }
    expect(() => MinorUnits.sum([MinorUnits.max, 1]), throwsFormatException);
  });

  Database sample() {
    final dir = Directory.systemTemp.createTempSync('shocknight_v14');
    final file = File('assets/sql/samples/v14_sample.db')
        .copySync('${dir.path}/test.db');
    final db = sqlite3.open(file.path);
    addTearDown(() {
      db.close();
      dir.deleteSync(recursive: true);
    });
    db.execute('PRAGMA foreign_keys=OFF');
    return db;
  }

  void migrate(Database db) {
    final sql = File('assets/sql/migrations/v15.sql').readAsStringSync();
    db.execute('BEGIN');
    try {
      for (final statement in splitSQLStatements(sql)) {
        db.execute(statement);
      }
      expect(db.select('PRAGMA foreign_key_check'), isEmpty);
      expect(db.select('PRAGMA integrity_check').single.values.single, 'ok');
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  test(
    'v14 upgrade preserves every posted amount, reference and account',
    () async {
      final db = sample();
      final names = [
        'transactions',
        'accounts',
        'goals',
        'budgets',
        'debts',
        'assets',
        'assetValuations',
        'accountSnapshots',
        'categories',
        'transactionTags',
        'holdingSnapshots',
      ];
      final columns = {
        'transactions': ['value', 'valueInDestiny'],
        'accounts': ['iniValue'],
        'goals': ['amount', 'initialAmount'],
        'budgets': ['limitAmount'],
        'debts': ['initialAmount'],
        'assetValuations': ['value'],
        'assets': ['initialValue'],
        'accountSnapshots': ['cash'],
      };
      final rows = {
        for (final table in names)
          table: db.select('SELECT * FROM $table ORDER BY 1,2'),
      };
      expect(rows['transactions'], isNotEmpty);
      migrate(db);
      for (final table in names) {
        final migrated = db.select('SELECT * FROM $table ORDER BY 1,2');
        expect(migrated.length, rows[table]!.length);
        for (final (i, row) in migrated.indexed) {
          for (final key in rows[table]!.columnNames) {
            final old = rows[table]![i][key];
            if ((columns[table] ?? []).contains(key) && old != null) {
              expect(row['${key}Minor'], isA<int>());
              expect(
                row[key],
                closeTo(old as num, 0.00000001),
                reason: '$table.$key was $old',
              );
            } else {
              expect(row[key], old, reason: '$table.$key');
            }
          }
        }
      }
      final fresh = AppDB.forTesting(NativeDatabase.memory());
      addTearDown(fresh.close);
      final tables = await fresh
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
          )
          .get();
      for (final entry in tables) {
        final table = entry.read<String>('name');
        final query = 'PRAGMA table_xinfo("$table")';
        final a = await fresh.customSelect(query).get();
        final b = db.select(query);
        expect(
          b.map((r) => r['name']),
          unorderedEquals(a.map((r) => r.data['name'])),
          reason: table,
        );
      }
    },
  );

  test(
    'an out-of-range amount rolls back v15 without dropping user history',
    () {
      final db = sample();
      db.execute(
        'UPDATE transactions SET value=1e30 WHERE rowid=(SELECT MIN(rowid) FROM transactions)',
      );
      final count = db
          .select('SELECT COUNT(*) FROM transactions')
          .single
          .values
          .single;
      expect(() => migrate(db), throwsA(isA<SqliteException>()));
      expect(
        db.select('SELECT COUNT(*) FROM transactions').single.values.single,
        count,
      );
      expect(
        db.select('PRAGMA table_info(accounts)').map((r) => r['name']),
        contains('iniValue'),
      );
      expect(db.select('PRAGMA table_info(sf_receipts)'), isEmpty);
    },
  );
}
