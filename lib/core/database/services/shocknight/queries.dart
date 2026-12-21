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
