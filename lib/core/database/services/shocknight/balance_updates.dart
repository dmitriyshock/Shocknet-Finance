import 'package:monekin/core/database/app_db.dart';

import 'analytics_service.dart';
import 'queries.dart';

/// Openings are different from current balances. Editing a current amount
/// depends on the ledger total too. All checks and writes share a transaction.
class BalanceUpdates {
  const BalanceUpdates(this.db);
  final AppDB db;

  static const _changed = FormatException('changed');

  Future<Balance> current(String id, {DateTime? now}) async {
    final t = now ?? DateTime.now();
    final before = DateTime(t.year, t.month, t.day + 1);
    final account = await db.firstRow(
      '''
      SELECT a.currencyId, c.decimalPlaces FROM accounts a
      JOIN currencies c ON a.currencyId=c.code
      WHERE a.id=? AND a.type='money' AND a.closingDate IS NULL AND a.date<?
    ''',
      [id, before],
    );
    if (account == null) throw _changed;
    final list = await AnalyticsService(db).currencyBalances(
      before,
      currency: account.read<String>('currencyId'),
      digits: account.read<int>('decimalPlaces'),
    );
    final item = list.where((b) => b.id == id).firstOrNull;
    if (item == null) throw _changed;
    return item;
  }

  /// Changing another account in a multi-account form must leave all
  /// untouched openings at their original precision, even on legacy databases.
  Future<void> setOpenings(List<Balance> original, Map<String, int> edits) =>
      db.transaction(() async {
        final accounts = {for (final b in original) b.id: b};
        if (accounts.length != original.length) throw _changed;
        for (final e in edits.entries) {
          final before = accounts[e.key];
          if (before == null ||
              before.currency != 'RUB' ||
              before.digits != 2) {
            throw _changed;
          }
          if (e.value != before.opening) await _update(before, e.value);
        }
      });

  Future<void> setCurrent(Balance before, int desired, {DateTime? now}) =>
      db.transaction(() async {
        _validate(desired);
        final actual = await current(before.id, now: now);
        if (actual.rawOpening != before.rawOpening ||
            actual.openingScale != before.openingScale ||
            actual.currency != before.currency ||
            actual.digits != before.digits ||
            actual.minor != before.minor) {
          throw _changed;
        }
        if (actual.minor == desired) return;
        _validate(actual.minor);
        _validate(actual.opening);
        final next = actual.opening + (desired - actual.minor);
        await _update(actual, next);
      });

  static void _validate(int n) {
    if (n < -MinorUnits.max || n > MinorUnits.max) {
      throw const FormatException('overflow');
    }
  }

  Future<void> _update(Balance before, int value) async {
    _validate(value);
    final n = await db.writeSql(
      db.accounts,
      '''
      UPDATE accounts SET iniValueMinor=?,iniValueScale=?
      WHERE id=? AND currencyId=? AND type='money' AND closingDate IS NULL
        AND iniValueMinor=? AND iniValueScale=?
        AND EXISTS(SELECT 1 FROM currencies WHERE code=? AND decimalPlaces=?)
      ''',
      [
        value,
        MinorUnits.scale(before.digits),
        before.id,
        before.currency,
        before.rawOpening,
        before.openingScale,
        before.currency,
        before.digits,
      ],
    );
    if (n != 1) throw _changed;
  }
}
