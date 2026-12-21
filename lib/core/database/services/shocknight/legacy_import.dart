import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:monekin/core/database/app_db.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';

import 'history_service.dart';

/// Original Monekin archives are SQLite files. Never copy their database
/// pages into the live app. Only data in expected ordinary tables is read,
/// and older schemas are migrated in a fresh in-memory database built from
/// the project's bundled schemas and trusted migration assets.
abstract final class LegacyImport {
  static bool supported(Uint8List data) =>
      data.length >= 100 &&
      data.length <= maxHistoryBytes &&
      ascii.decode(data.sublist(0, 16), allowInvalid: true) ==
          'SQLite format 3\x00';

  static Future<HistoryData> read(AppDB db, Uint8List bytes) async {
    if (!supported(bytes)) throw const FormatException('legacy');
    final fields = await HistoryService(db).columns(chats: true);
    final schemas = await rootBundle.loadString(
      'assets/sql/legacy_schemas.json',
    );
    final migrations = {
      for (int i = 5; i <= 15; i++)
        i: await rootBundle.loadString('assets/sql/migrations/v$i.sql'),
    };
    return Isolate.run(() => convert(bytes, fields, schemas, migrations));
  }

  static HistoryData convert(
    Uint8List bytes,
    HistoryColumns fields,
    String localSchemas,
    Map<int, String> migrations,
  ) {
    if (!supported(bytes)) throw const FormatException('legacy');
    final directory = Directory.systemTemp.createTempSync('sn-migrate-');
    Database? opened, target;
    try {
      final file = File(path.join(directory.path, 'input.db'))
        ..writeAsBytesSync(bytes, flush: true);
      final src = opened = sqlite3.open(file.path, mode: OpenMode.readOnly);
      src.execute('PRAGMA trusted_schema=OFF');
      src.execute('PRAGMA query_only=ON');
      final schema = src.select('SELECT type,sql FROM sqlite_master');
      if (schema.length > 400 ||
          schema.any(
            (e) =>
                ['view', 'trigger'].contains(e['type']) ||
                RegExp(
                  r'\bVIRTUAL\s+TABLE\b',
                  caseSensitive: false,
                ).hasMatch((e['sql'] as String?) ?? ''),
          )) {
        throw const FormatException('schema');
      }
      final version = int.tryParse(
        src
            .select(
              "SELECT appDataValue FROM appData WHERE appDataKey='dbVersion'",
            )
            .single
            .values
            .single
            .toString(),
      );
      if (version == null ||
          version < 4 ||
          version > 15 ||
          src.select('PRAGMA quick_check(1)').single.values.first != 'ok') {
        throw const FormatException('history_version');
      }
      Database db = src;
      if (version < 15) {
        final trusted = jsonDecode(localSchemas);
        final copy = target = sqlite3.openInMemory();
        copy.execute('PRAGMA trusted_schema=OFF');
        copy.execute('PRAGMA foreign_keys=OFF');
        copy.execute('BEGIN');
        for (final index in trusted['versions']['$version'] as List) {
          copy.execute(trusted['schemas'][index] as String);
        }
        // Table and column names come solely from our packaged schemas.
        final tables = copy.select(
          "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
        );
        int count = 0;
        for (final table in tables) {
          final name = table['name'] as String;
          final cols = copy
              .select('PRAGMA table_info("$name")')
              .map((r) => r['name'] as String)
              .toList();
          final rows = _rows(src, name, cols);
          count += rows.length;
          if (count > maxHistoryRows) throw const FormatException('too_large');
          final statement = copy.prepare(
            'INSERT INTO "$name" VALUES (${List.filled(cols.length, '?').join(',')})',
          );
          try {
            for (final r in rows) {
              statement.execute([for (final key in cols) r[key]]);
            }
          } finally {
            statement.close();
          }
        }
        for (int i = version + 1; i <= 15; i++) {
          for (final sql in splitSQLStatements(migrations[i]!)) {
            copy.execute(sql);
          }
        }
        copy.execute('COMMIT');
        db = copy;
      }
      final currency = db
          .select(
            "SELECT settingValue FROM userSettings WHERE settingKey='preferredCurrency'",
          )
          .firstOrNull
          ?.values
          .first;
      final results = <String, List<HistoryRow>>{};
      for (final name in [
        ...financeTables,
        if (version == 15) ...conversationTables,
      ]) {
        results[name] = _rows(
          db,
          name,
          fields[name]!.map((c) => c.name).toList(),
        );
      }
      return HistoryData(
        schema: 15,
        created: DateTime.now().toUtc(),
        tables: results,
        currency: currency is String ? currency : 'RUB',
        chats: version == 15,
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('legacy');
    } finally {
      target?.close();
      opened?.close();
      directory.deleteSync(recursive: true);
    }
  }

  static List<HistoryRow> _rows(
    Database db,
    String table,
    List<String> fields,
  ) {
    final actual = db
        .select('PRAGMA table_info("$table")')
        .map((e) => e['name'])
        .toSet();
    if (!actual.containsAll(fields)) throw const FormatException('columns');
    final cols = fields.map((s) => '"$s"').join(',');
    final rows = db.select(
      'SELECT $cols FROM "$table" ORDER BY rowid LIMIT ${maxHistoryRows + 1}',
    );
    if (rows.length > maxHistoryRows) throw const FormatException('too_large');
    return [
      for (final row in rows) {for (final col in fields) col: row[col]},
    ];
  }
}
