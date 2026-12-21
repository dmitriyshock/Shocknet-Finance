import 'dart:convert';
import 'dart:typed_data';

import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'queries.dart';

typedef HistoryRow = Map<String, Object?>;
typedef HistoryTables = Map<String, List<HistoryRow>>;
typedef HistoryColumn = ({String name, String type});
typedef HistoryColumns = Map<String, List<HistoryColumn>>;

/// Portable, logical data only. The order follows dependencies. The importer
/// never executes SQL, schema objects, paths or table names supplied by a file.
const financeTables = <String>[
  'currencies',
  'exchangeRates',
  'categories',
  'accounts',
  'debts',
  'assets',
  'assetValuations',
  'securities',
  'securityPrices',
  'taxonomies',
  'taxonomyCategories',
  'securityTaxonomyAssignments',
  'holdings',
  'accountSnapshots',
  'holdingSnapshots',
  'transactions',
  'tags',
  'transactionTags',
  'transactionFilterSets',
  'savedFilters',
  'budgets',
  'goals',
  'sf_batches',
  'sf_receipts',
  'sf_items',
  'sf_ledger',
  'sf_claims',
  'sf_imports',
  'sf_rules',
  'sf_corrections',
  'sf_cards',
];
const conversationTables = ['sf_threads', 'sf_messages'];
const maxHistoryBytes = 46 * 1024 * 1024;
const maxHistoryRows = 350000;

class HistoryData {
  const HistoryData({
    required this.schema,
    required this.created,
    required this.tables,
    required this.currency,
    required this.chats,
  });
  final int schema;
  final DateTime created;
  final HistoryTables tables;
  final String currency;
  final bool chats;
  int get payments => tables['transactions']!.length;
  int get receipts => tables['sf_receipts']!.length;
  int get accounts => tables['accounts']!.length;
  List<String> get names => [
    ...financeTables,
    if (chats) ...conversationTables,
  ];

  HistoryRow get payload => {
    'schema': schema,
    'currency': currency,
    'chats': chats,
    'tables': tables,
  };
  String get fingerprint => digestBytes(utf8.encode(jsonEncode(payload)));
  Uint8List encode() {
    final content = {
      'format': 'shocknet.history',
      'version': 1,
      'created': created.toUtc().toIso8601String(),
      ...payload,
    };
    final digest = digestBytes(utf8.encode(jsonEncode(content)));
    final bytes = utf8.encode(jsonEncode({...content, 'sha256': digest}));
    if (bytes.length > maxHistoryBytes) {
      throw const FormatException('too_large');
    }
    return bytes;
  }

  static HistoryData decode(Uint8List bytes) {
    if (bytes.length > maxHistoryBytes) {
      throw const FormatException('too_large');
    }
    final raw = jsonDecode(utf8.decode(bytes));
    if (raw is! Map<String, dynamic> ||
        !const {
          'shocknet.history',
          'shocknight.history',
        }.contains(raw['format']) ||
        raw['version'] != 1 ||
        raw['schema'] is! int ||
        raw['created'] is! String ||
        raw['chats'] is! bool ||
        raw['currency'] is! String ||
        raw['tables'] is! Map<String, dynamic> ||
        raw.length != 8) {
      throw const FormatException('history_version');
    }
    final sha = raw.remove('sha256');
    if (sha != digestBytes(utf8.encode(jsonEncode(raw)))) {
      throw const FormatException('integrity');
    }
    final input = raw['tables'] as Map<String, dynamic>;
    final data = HistoryData(
      schema: raw['schema'] as int,
      created: DateTime.parse(raw['created'] as String),
      currency: raw['currency'] as String,
      chats: raw['chats'] as bool,
      tables: {},
    );
    if (input.length != data.names.length) {
      throw const FormatException('tables');
    }
    int records = 0;
    for (final key in data.names) {
      final rows = input[key];
      if (rows is! List || rows.any((e) => e is! Map<String, dynamic>)) {
        throw const FormatException('table');
      }
      records += rows.length;
      if (records > maxHistoryRows) throw const FormatException('too_large');
      data.tables[key] = rows.cast<HistoryRow>();
    }
    return data;
  }
}

class HistoryService {
  const HistoryService(this.db);
  final AppDB db;

  Future<HistoryColumns> columns({required bool chats}) async {
    final result = <String, List<HistoryColumn>>{};
    for (final name in [...financeTables, if (chats) ...conversationTables]) {
      final rows = await db.rows('PRAGMA table_info("$name")');
      if (rows.isEmpty) throw const FormatException('schema');
      result[name] = [
        for (final row in rows)
          (
            name: row.read<String>('name'),
            type: row.read<String>('type').toUpperCase(),
          ),
      ]..sort((a, b) => a.name.compareTo(b.name));
    }
    return result;
  }

  Future<HistoryData> snapshot({bool chats = false}) =>
      db.transaction(() async {
        final specs = await columns(chats: chats);
        final tables = <String, List<HistoryRow>>{};
        int count = 0;
        for (final entry in specs.entries) {
          final fields = entry.value.map((c) => '"${c.name}"').join(',');
          final rows = await db.rows(
            'SELECT $fields FROM "${entry.key}" ORDER BY rowid',
          );
          count += rows.length;
          if (count > maxHistoryRows) throw const FormatException('too_large');
          tables[entry.key] = [for (final row in rows) row.data];
        }
        final prefs = await db.firstRow(
          "SELECT settingValue FROM userSettings WHERE settingKey='preferredCurrency'",
        );
        return HistoryData(
          schema: db.schemaVersion,
          created: DateTime.now().toUtc(),
          currency: prefs?.readNullable<String>('settingValue') ?? 'RUB',
          chats: chats,
          tables: tables,
        );
      });

  static void _validateTree(List<HistoryRow> rows, String parent, int depth) {
    final parents = {for (final row in rows) row['id']: row[parent]};
    for (final id in parents.keys) {
      var key = parents[id], n = 0;
      while (key != null) {
        if (++n > depth || key == id || !parents.containsKey(key)) {
          throw const FormatException('hierarchy');
        }
        key = parents[key];
      }
    }
  }

  static void _validateRows(HistoryData data, HistoryColumns schema) {
    if (schema.length != data.tables.length) {
      throw const FormatException('schema');
    }
    int count = 0;
    for (final entry in schema.entries) {
      final rows = data.tables[entry.key];
      if (rows == null) throw const FormatException('tables');
      count += rows.length;
      if (count > maxHistoryRows) throw const FormatException('too_large');
      for (final r in rows) {
        if (r.length != entry.value.length) {
          throw const FormatException('columns');
        }
        for (final column in entry.value) {
          if (!r.containsKey(column.name)) {
            throw const FormatException('columns');
          }
          final v = r[column.name];
          if (v == null) continue;
          final correct = switch (column.type) {
            'TEXT' =>
              v is String && v.length <= 2 * 1024 * 1024 && !v.contains('\x00'),
            'INTEGER' =>
              v is int && v >= -MinorUnits.max && v <= MinorUnits.max,
            'REAL' => v is num && v.isFinite,
            _ => false,
          };
          if (!correct) throw const FormatException('value');
          if (v is String &&
              const {
                'date',
                'closingDate',
                'startDate',
                'endDate',
                'created',
                'updated',
                'changed',
                'purchased',
              }.contains(column.name)) {
            if (v.length > 60 || DateTime.tryParse(v) == null) {
              throw const FormatException('date');
            }
          }
        }
      }
    }
    final currencies = data.tables['currencies']!;
    if (!currencies.any((e) => e['code'] == data.currency) ||
        !currencies.any((e) => e['code'] == 'RUB' && e['decimalPlaces'] == 2)) {
      throw const FormatException('currency');
    }
    for (final e in currencies) {
      final precision = e['decimalPlaces'];
      if (precision is! int || precision < 0 || precision > 8) {
        throw const FormatException('precision');
      }
    }
    _validateTree(data.tables['categories']!, 'parentCategoryID', 1);
    _validateTree(data.tables['taxonomyCategories']!, 'parentID', 48);
    _validateTree(data.tables['sf_receipts']!, 'original_id', 32);
    for (final tx in data.tables['transactions']!) {
      if (tx['intervalEach'] is int && (tx['intervalEach'] as int) <= 0) {
        throw const FormatException('interval');
      }
      if (tx['type'] == 'T' && tx['accountID'] == tx['receivingAccountID']) {
        throw const FormatException('transfer');
      }
    }
  }

  Future<void> check() async {
    final fk = await db.rows('PRAGMA foreign_key_check');
    final integrity = await db.rows('PRAGMA integrity_check(1)');
    if (fk.isNotEmpty ||
        integrity.length != 1 ||
        integrity.single.data.values.first != 'ok') {
      throw const FormatException('integrity');
    }
    final incorrect = await db.firstRow('''
      SELECT l.tx FROM sf_ledger l JOIN transactions t ON t.id=l.tx
      JOIN accounts a ON a.id=t.accountID
      LEFT JOIN accounts dest ON dest.id=t.receivingAccountID
      WHERE a.currencyId!='RUB' OR a.type!='money' OR t.valueScale!=100 OR
        t.intervalPeriod IS NOT NULL OR
        (l.kind='income' AND (t.type!='I' OR t.valueMinor<=0)) OR
        (l.kind='expense' AND (t.type!='E' OR t.valueMinor>=0)) OR
        (l.kind='refund' AND (t.type!='E' OR t.valueMinor<=0)) OR
        (l.refund_of IS NOT NULL AND l.kind!='refund') OR
        (l.kind='transfer' AND (t.type!='T' OR t.valueMinor<=0 OR
          dest.currencyId IS NOT 'RUB' OR t.valueInDestinyScale!=100 OR
          t.valueInDestinyMinor IS NOT t.valueMinor OR l.receipt_id IS NOT NULL))
      LIMIT 1
    ''');
    // Count each payment once. Joining items in the same aggregation would
    // multiply a split payment by the number of goods.
    final unbalanced = await db.firstRow('''
      SELECT r.id FROM sf_receipts r LEFT JOIN sf_ledger l ON l.receipt_id=r.id
      LEFT JOIN transactions t ON l.tx=t.id
      GROUP BY r.id HAVING r.currency!='RUB' OR COUNT(t.id)=0 OR
        COUNT(t.id)!=COUNT(DISTINCT t.accountID) OR
        SUM(abs(t.valueMinor)) != r.total_minor OR
        MIN(l.kind)!=MAX(l.kind) OR (MIN(l.kind)='refund')!=r.refund LIMIT 1
    ''');
    final basket = await db.firstRow('''
      SELECT r.id FROM sf_receipts r JOIN sf_items i ON i.receipt_id=r.id
      GROUP BY r.id HAVING SUM(i.allocated_minor)!=r.total_minor OR
        SUM(i.total_minor)<=0 OR COUNT(*)>1000 LIMIT 1
    ''');
    final overpaid = await db.firstRow('''
      SELECT l.refund_of FROM sf_ledger l JOIN transactions t ON t.id=l.tx
      JOIN transactions sale ON sale.id=l.refund_of
      JOIN accounts a ON a.id=sale.accountID
      GROUP BY l.refund_of HAVING a.currencyId!='RUB' OR sale.type!='E' OR
        sale.valueScale!=100 OR sale.valueMinor>=0 OR
        SUM(t.valueMinor)>-sale.valueMinor LIMIT 1
    ''');
    if (incorrect != null ||
        unbalanced != null ||
        basket != null ||
        overpaid != null) {
      throw const FormatException('integrity');
    }
  }

  /// Replace only whitelisted history. All foreign keys and integrity checks
  /// are tested before commit. Credentials, lock settings, cloud grants,
  /// executable preferences and the installed schema stay local.
  Future<void> replace(HistoryData data, {required String expected}) async {
    if (data.schema != db.schemaVersion) {
      throw const FormatException('history_version');
    }
    final fields = await columns(chats: data.chats);
    _validateRows(data, fields);
    await db.transaction(() async {
      await db.customStatement('UPDATE sf_sync SET enabled=enabled WHERE 0');
      if ((await snapshot(chats: data.chats)).fingerprint != expected) {
        throw const FormatException('changed');
      }
      await db.customStatement('PRAGMA defer_foreign_keys=ON');
      await db.customStatement(
        "UPDATE sf_sync SET enabled=0 WHERE id LIKE 'drive:%'",
      );
      await db.customStatement(
        "UPDATE userSettings SET settingValue='0' WHERE settingKey='autoBackupEnabled'",
      );
      // Stop any pending mail import from replaying obsolete cursors against
      // the new history. Reactivation must select an account again.
      await db.customStatement(
        "UPDATE sf_sync SET enabled=0,account_id=NULL,cursor=NULL,next_page=NULL,last_error='restored' WHERE id LIKE 'gmail:%'",
      );
      for (final name in fields.keys.toList().reversed) {
        await db.customStatement('DELETE FROM "$name"');
      }
      for (final entry in fields.entries) {
        final names = entry.value.map((c) => c.name).toList();
        final columns = names.map((c) => '"$c"').join(',');
        final values = '(${List.filled(names.length, '?').join(',')})';
        final rows = data.tables[entry.key]!;
        final step = 900 ~/ names.length;
        for (int i = 0; i < rows.length; i += step) {
          final part = rows.skip(i).take(step).toList();
          await db.customStatement(
            'INSERT INTO "${entry.key}" ($columns) VALUES ${List.filled(part.length, values).join(',')}',
            [
              for (final row in part)
                for (final name in names) row[name],
            ],
          );
        }
      }
      await db.customStatement(
        "UPDATE userSettings SET settingValue=? WHERE settingKey='preferredCurrency'",
        [data.currency],
      );
      await check();
      db.markTablesUpdated(db.allTables);
    });
  }
}
