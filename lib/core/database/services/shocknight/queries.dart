import 'package:drift/drift.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:uuid/uuid.dart';

String newId() => const Uuid().v4();
String utcNow() => DateTime.now().toUtc().toIso8601String();

List<Variable> sqlValues(List<Object?> values) => [
  for (final v in values)
    switch (v) {
      String() => Variable.withString(v),
      int() => Variable.withInt(v),
      bool() => Variable.withBool(v),
      DateTime() => Variable.withDateTime(v),
      double() => Variable.withReal(v),
      null => const Variable<String>(null),
      _ => throw ArgumentError('unsupported_sql_value'),
    },
];

/// Migration 15 keeps up to eight places for legacy rows that were not
/// representable at the configured currency scale. Normalize each RUB posting
/// to kopecks using integer arithmetic, with ties rounded away from zero.
/// Column names are closed over this enum, never derived from external data.
enum RubColumn {
  opening('a.iniValue'),
  posted('t.value'),
  arrival('t.valueInDestiny'),
  budget('limitAmount');

  const RubColumn(this.field);
  final String field;
  String get kopecks => atPrecision(2);

  /// Both scales are powers of ten. The integer divisions are exact before
  /// choosing the nearest representable amount at the target precision.
  String atPrecision(int digits) {
    final target = MinorUnits.scale(digits);
    final value = '${field}Minor';
    final scale = '${field}Scale';
    return '''(CASE
      WHEN $scale=$target THEN $value
      WHEN $scale<$target THEN $value*($target/$scale)
      ELSE ($value + CASE WHEN $value<0 THEN -($scale/(2*$target)) ELSE $scale/(2*$target) END)/($scale/$target)
      END)''';
  }
}

/// SQL is always supplied by app code. External data only enters via bindings.
extension FinanceQueries on AppDB {
  Future<List<QueryRow>> rows(String sql, [List<Object?> args = const []]) =>
      customSelect(sql, variables: sqlValues(args)).get();

  Future<QueryRow?> firstRow(
    String sql, [
    List<Object?> args = const [],
  ]) async => (await rows(sql, args)).firstOrNull;

  Future<int> writeSql(
    TableInfo table,
    String sql, [
    List<Object?> args = const [],
  ]) => customUpdate(sql, variables: sqlValues(args), updates: {table});

  Future<bool> hasBankClaim(String tx) async =>
      await firstRow(
        "SELECT 1 FROM sf_claims WHERE tx=? AND fingerprint LIKE 'bank:%' LIMIT 1",
        [tx],
      ) !=
      null;

  Future<String?> option(String key) async => (await firstRow(
    'SELECT setting FROM sf_settings WHERE name=?',
    [key],
  ))?.read<String>('setting');

  Future<void> putOption(String key, String? value) async {
    if (value == null) {
      await writeSql(sfSettings, 'DELETE FROM sf_settings WHERE name=?', [key]);
    } else {
      await writeSql(
        sfSettings,
        'INSERT INTO sf_settings(name,setting) VALUES(?,?) ON CONFLICT(name) DO UPDATE SET setting=excluded.setting',
        [key, value],
      );
    }
  }

  /// Trigger one dashboard refresh per committed change. Large reads and
  /// computations are done only by visible pages.
  Stream<int> watchFinances() => customSelect(
    'SELECT 1',
    readsFrom: {
      transactions,
      accounts,
      categories,
      sfLedger,
      sfItems,
      sfReceipts,
      sfImports,
      sfSync,
      sfSettings,
      sfCards,
      budgets,
      goals,
    },
  ).watchSingle().map((_) => DateTime.now().microsecondsSinceEpoch);
}
