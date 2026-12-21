import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/ai_categorizer.dart';
import 'package:monekin/core/database/services/shocknight/category_matcher.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'database_fixture.dart';

void main() {
  late AppDB db;
  final draft = FinanceDraft(
    merchant: 'Особая покупка',
    totalMinor: 250010,
    date: DateTime(2026, 1, 1),
    notes: 'Специальные заметки',
    accountId: 'sf-card',
    receipt: true,
    source: DraftSource.file,
    items: const [
      LineItem(name: 'Креветки', totalMinor: 200001),
      LineItem(name: 'Хрустики', totalMinor: 20000),
      LineItem(name: 'Флаксон', totalMinor: 20000),
      LineItem(name: 'ФитоФит https://example.com 44563563', totalMinor: 10009),
    ],
  );
  setUp(() async {
    db = await financeFixture();
  });
  tearDown(() async {
    await db.close();
  });
  test(
    'learned and user rules, dictionaries and manually reviewed rows beat AI',
    () async {
      await CategoryMatcher.addRule(db, 'item', 'Хрустики', '2_9');
      await CategoryMatcher.remember(db, 'item', 'Флаксон', null, '6_6');
      final base = (await CategoryMatcher.load(db)).classify(draft);
      final proposal = await CategoryProposal.prepare(db, base);
      expect(proposal.candidates.single.label, 'ФитоФит');
      for (final term in [
        'sf-card',
        'Специальные',
        '2026',
        '250010',
        '44563563',
        'example.com',
        'Креветки',
      ]) {
        expect(proposal.payload.toString(), isNot(contains(term)));
      }
      final index = proposal.categories.indexWhere((e) => e.id == '1_2');
      final reviewed = proposal.apply('[$index]');
      expect(reviewed.items.map((e) => e.categoryId), [
        '2_4',
        '2_9',
        '6_6',
        '1_2',
      ]);
      expect(reviewed.totalMinor, draft.totalMinor);
      expect(
        (await CategoryProposal.prepare(db, reviewed)).candidates,
        isEmpty,
      );
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );
  test('untrusted answers cannot inject tools or amount changes', () async {
    final input = draft.copyWith(items: [], categoryId: null);
    final proposal = await CategoryProposal.prepare(db, input);
    expect(proposal.candidates.single.index, -1);
    expect(proposal.apply('[null]').categoryId, isNull);
    for (final invalid in [
      '{}',
      '[]',
      '[2, 1]',
      '[-1]',
      '[true]',
      '[999]',
      '[{"amount":3}]',
      '["2"]',
      'delete_transaction',
    ]) {
      expect(() => proposal.apply(invalid), throwsFormatException);
    }
    expect(await db.select(db.transactions).get(), isEmpty);
  });
}
