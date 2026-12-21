import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'analytics_service.dart';
import 'category_matcher.dart';
import 'queries.dart';

typedef UserChoices = ({
  List<SfCard> cards,
  Map<String, String> accounts,
  Set<String> ambiguous,
  Map<String, CategoryInfo> categories,
  List<SfRule> rules,
  List<SfCorrection> corrections,
});

/// Local preferences that influence statement import and classification.
/// The table carries suffixes only. It never needs a PAN, CVV or bank login.
class FinancePreferences {
  FinancePreferences(this.db);
  final AppDB db;

  static const targets = {
    'merchant',
    'item',
    'sender',
    'recipient',
    'description',
  };
  static bool validLabel(String input) =>
      input.trim().isNotEmpty &&
      input.length <= 48 &&
      !RegExp(r'[\x00-\x1f]').hasMatch(input) &&
      input.replaceAll(RegExp(r'\D'), '').length <= 4;
  Future<Map<String, String>> accounts() async => {
    for (final a in await AnalyticsService(
      db,
    ).balances(DateTime.now().add(const Duration(seconds: 1))))
      if (!a.saving) a.id: a.name,
  };

  static Map<String, Set<String>> _groups(
    Iterable<SfCard> cards,
    Map<String, String> accounts,
  ) {
    final groups = <String, Set<String>>{};
    for (final c in cards) {
      if (c.suffix != null && accounts.containsKey(c.accountId)) {
        (groups[c.suffix!] ??= <String>{}).add(c.accountId);
      }
    }
    return groups;
  }

  Future<Map<String, String>> cardLookup(Map<String, String> accounts) async {
    final cards = await db.select(db.sfCards).get();
    return {
      for (final entry in _groups(cards, accounts).entries)
        if (entry.value.length == 1) entry.key: entry.value.single,
    };
  }

  Future<UserChoices> load() => db.transaction(() async {
    final accts = await accounts();
    final cards = await db.select(db.sfCards).get();
    final groups = _groups(cards, accts);
    final learned = await db.rows('''
      SELECT * FROM (SELECT *,ROW_NUMBER() OVER (
        PARTITION BY target,normalized ORDER BY changed DESC,rowid DESC) AS position
        FROM sf_corrections)
      WHERE position=1 ORDER BY changed DESC
    ''');
    return (
      cards: cards,
      accounts: accts,
      ambiguous: {
        for (final e in groups.entries)
          if (e.value.length > 1) e.key,
      },
      categories: await AnalyticsService(db).categoryMap(),
      rules: (await CategoryMatcher.load(db)).rules,
      corrections: [for (final r in learned) db.sfCorrections.map(r.data)],
    );
  });

  Future<void> putCard({
    String? id,
    required String account,
    required String label,
    required String suffix,
  }) => db.transaction(() async {
    if (!RegExp(r'^[0-9]{4}$').hasMatch(suffix) || !validLabel(label)) {
      throw const FormatException('card');
    }
    if (!(await accounts()).containsKey(account)) {
      throw const FormatException('account');
    }
    if (await db.firstRow(
          'SELECT 1 FROM sf_cards WHERE id!=? AND account_id=? AND suffix=?',
          [id ?? '', account, suffix],
        ) !=
        null) {
      throw const FormatException('same_card');
    }
    final row = SfCard(
      id: id ?? newId(),
      accountId: account,
      label: label.trim(),
      suffix: suffix,
    );
    if (id == null) {
      await db.into(db.sfCards).insert(row);
    } else if (!await db.update(db.sfCards).replace(row)) {
      throw const FormatException('changed');
    }
  });

  Future<void> putRule({
    String? id,
    required String target,
    required String text,
    required String category,
    required int priority,
  }) => db.transaction(() async {
    final pattern = normalizeName(text);
    if (!targets.contains(target) ||
        pattern.isEmpty ||
        pattern.length > 160 ||
        priority < 0 ||
        priority > 999) {
      throw const FormatException('pattern');
    }
    final allowed = (await CategoryMatcher.load(db)).eligible[category];
    if (allowed == null ||
        target == 'sender' && allowed == 'E' ||
        (target == 'recipient' || target == 'item') && allowed == 'I') {
      throw const FormatException('pattern');
    }
    if (await db.firstRow(
          'SELECT 1 FROM sf_rules WHERE id!=? AND target=? AND pattern=?',
          [id ?? '', target, pattern],
        ) !=
        null) {
      throw const FormatException('same_rule');
    }
    final row = SfRule(
      id: id ?? newId(),
      target: target,
      pattern: pattern,
      categoryId: category,
      priority: priority,
    );
    if (id == null) {
      await db.into(db.sfRules).insert(row);
    } else if (!await db.update(db.sfRules).replace(row)) {
      throw const FormatException('changed');
    }
  });

  Future<void> forget(Object value) async {
    switch (value) {
      case SfCard():
        await db.delete(db.sfCards).delete(value);
      case SfRule():
        await db.delete(db.sfRules).delete(value);
      case SfCorrection():
        // Forget all old corrections for the same key, so an earlier,
        // now-unwanted preference cannot silently become active again.
        await db.writeSql(
          db.sfCorrections,
          'DELETE FROM sf_corrections WHERE target=? AND normalized=? AND changed<=?',
          [value.target, value.normalized, value.changed],
        );
      default:
        throw const FormatException('preference');
    }
  }
}
