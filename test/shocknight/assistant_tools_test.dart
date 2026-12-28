import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/shocknight/assistant_intents.dart';
import 'package:monekin/core/database/services/shocknight/assistant_tools.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/model_request.dart';

import 'database_fixture.dart';

void main() {
  late AppDB db;
  late AssistantTools tools;
  final now = DateTime(2026, 1, 26, 12);
  final period = ReportWindow.forDate(now);
  Future<ToolAnswer> ask(String q, {FunctionCall? call}) =>
      tools.answer(q, period, clock: now, call: call);
  setUp(() async {
    db = await financeFixture();
    tools = AssistantTools(db);
    final l = LedgerService(db);
    FinanceDraft entry(String name, String id, int price, int day) =>
        FinanceDraft(
          merchant: name,
          categoryId: id,
          date: DateTime(2026, 1, day),
          source: DraftSource.manual,
          totalMinor: price,
        );
    await l.saveBatch(
      [
        entry('АЗС №3', '5_2', 150000, 3),
        entry('Столовая', '2_10', 51200, 4),
        entry('Ozon', '3_4', 17600, 5).copyWith(oneOff: true),
        entry('Wildberries', '3_4', 3900, 6),
        entry('Озон', '3_4', 12000, 7),
        entry('Сестре', '19', 100000, 8),
        entry('Кинотеатр', '4_5', 29900, 9).copyWith(subscription: true),
        entry('АЗС', '5_2', 30000, -1),
        entry('Пицца', '2_1', 25000, -35),
        entry('Лента', '2_2', 250001, 2).copyWith(
          receipt: true,
          source: DraftSource.file,
          items: const [
            LineItem(
              name: 'Креветки королевские',
              totalMinor: 200001,
              categoryId: '2_4',
            ),
            LineItem(name: 'Мыло', totalMinor: 50000, categoryId: '6_6'),
          ],
          payments: const [
            Payment('sf-card', 180000),
            Payment('sf-cash', 70001),
          ],
        ),
      ],
      confirmed: true,
      action: ImportAction.separate,
    );
    final payment = await l.save(entry('Лента', '2_2', 30000, 10));
    await l.save(
      entry(
        'Лента',
        '2_2',
        20000,
        11,
      ).copyWith(kind: FlowKind.refund, refundOf: payment.tx),
    );
  });
  tearDown(() async {
    await db.close();
  });
  test(
    'January resolves December and November across the year boundary',
    () async {
      final sum = await ask('Сколько я потратил за декабрь?');
      expect(sum.expense, 30000);
      final diff = await ask('Сравни ноябрь и декабрь.');
      expect(diff.previousExpense, 25000);
      expect(diff.expense, 30000);
      expect((await ask('Сколько я потратил за декабрь 2024?')).expense, 0);
    },
  );
  test(
    'categories reflect item-level details, refunds and exceptional purchases',
    () async {
      expect((await ask('Сколько потратил на продукты?')).expense, 210001);
      expect((await ask('Сколько потратил на бензин?')).expense, 150000);
      expect(
        (await ask('Сколько денег уходит на питание на работе?')).expense,
        51200,
      );
      expect(
        (await ask('Сколько потратил без учёта разовых крупных покупок?'))
            .expense,
        607001,
      );
      expect((await ask('Куда у меня уходят деньги?')).expense, 624601);
      expect(
        (await ask('Найди все переводы родственникам')).rows.single.title,
        'Сестре',
      );
    },
  );
  test('compare matching lines only, including mixed baskets, stores, split payments and partial refunds', () async {
    final prior = await LedgerService(db).save(
      FinanceDraft(
        merchant: 'Магнит',
        date: DateTime(2025, 12, 8),
        accountId: 'sf-card',
        source: DraftSource.file,
        totalMinor: 70100,
        receipt: true,
        items: const [
          LineItem(name: 'Креветки мелкие', totalMinor: 20000),
          LineItem(name: 'Креветки королевские', totalMinor: 10100),
          LineItem(name: 'Кофе', totalMinor: 40000),
        ],
      ),
      confirmed: true,
    );
    await LedgerService(db).save(
      FinanceDraft(
        merchant: 'Магнит',
        date: DateTime(2025, 12, 10),
        kind: FlowKind.refund,
        refundOf: prior.tx,
        accountId: 'sf-card',
        source: DraftSource.manual,
        totalMinor: 20000,
        receipt: true,
        items: const [LineItem(name: 'Креветки мелкие', totalMinor: 20000)],
      ),
      confirmed: true,
    );
    final local = await ask('Сравни расходы на креветки за декабрь и январь');
    expect(local.expense, 200001);
    expect(local.previousExpense, 10100);
    expect(local.income, isNull);
    expect(local.previousIncome, isNull);
    expect(local.aggregate()['previousPeriod'], ['2025-12-01', '2025-12-31']);
    expect(local.aggregate().toString(), isNot(contains('Лента')));
    final merchant = await ask('Сравни креветки в Ленте за декабрь и январь');
    expect(merchant.expense, 200001);
    expect(merchant.previousExpense, 0);
    final fromProvider = await ask(
      'Сравни расходы на креветки',
      call: (name: 'compare_periods', arguments: {'product': 'кревет'}),
    );
    expect(fromProvider.expense, 200001);
    expect(fromProvider.previousExpense, 10100);
    expect(
      (await ask('Сколько на креветки в Магните за декабрь')).expense,
      10100,
    );
    expect(
      (await ask('Сколько потратил на товар «Мыло» в Ленте')).expense,
      50000,
    );
    expect((await ask('Товары из Ozon по частоте')).rows, isEmpty);
    expect(
      (await ask(
        'Креветки',
        call: (name: 'get_receipt_items', arguments: {'query': 'кревет'}),
      )).expense,
      200001,
    );
  });

  test(
    'product queries do not include other goods or double-count split cards',
    () async {
      final items = await ask('Сколько я потратил на креветки за месяц?');
      expect(items.expense, 200001);
      expect(items.purchases, 1);
      expect(items.rows.single.count, 1);
      expect(
        (await ask('Какие товары я покупаю чаще всего?')).rows,
        hasLength(2),
      );
      expect((await ask('Покажи чеки')).rows.single.minor, -250001);
    },
  );
  test(
    'shop matching does not include unrelated marketplace purchases',
    () async {
      final shops = await ask('Покажи все покупки в Ozon.');
      expect(shops.rows.map((v) => v.title), ['Озон', 'Ozon']);
      expect(shops.expense, 29600);
      expect(shops.aggregate().toString(), isNot(contains('Ozon')));
      expect(
        (await ask('Какие у меня регулярные платежи?')).rows.single.title,
        'Кинотеатр',
      );
    },
  );
  test(
    'all tools are bound and execution is read-only, including explicit writes',
    () async {
      expect(financeSchemas, hasLength(15));
      final prior = await db.select(db.transactions).get();
      const commands = {
        'create_transaction': 'Добавь расход на бензин 1500 рублей.',
        'delete_transaction': 'Удали расходы на бензин',
        'update_transaction': 'Измени покупку в Ozon',
        'categorize_transaction': 'Измени категорию для Ozon',
      };
      for (final schema in financeSchemas) {
        final name = schema['name'] as String;
        final data = await ask(
          commands[name] ?? 'Расходы',
          call: (name: name, arguments: const {}),
        );
        expect(data.intent.name, name);
        if (commands.containsKey(name)) {
          expect(data.aggregate, throwsFormatException);
        }
        if (name == 'create_transaction') {
          expect(data.drafts.single.totalMinor, 150000);
          expect(data.drafts.single.categoryId, '5_2');
          expect(data.drafts.single.source, DraftSource.assistant);
        }
      }
      expect(await db.select(db.transactions).get(), prior);
    },
  );
  test(
    'model may not authorize changes, introduce SQL or invalid dates',
    () async {
      for (final call in <FunctionCall>[
        (name: 'drop_table', arguments: {}),
        (name: 'create_transaction', arguments: {}),
        (name: 'delete_transaction', arguments: {}),
        (name: 'get_summary', arguments: {'sql': 'DROP TABLE transactions'}),
        (name: 'get_summary', arguments: {'skipOneOff': '1'}),
        (name: 'get_summary', arguments: {'start': '2026-03-01'}),
        (
          name: 'get_summary',
          arguments: {'start': '2026-02-29', 'end': '2026-03-01'},
        ),
        (
          name: 'get_summary',
          arguments: {'start': '2026-03-10', 'end': '2026-03-01'},
        ),
      ]) {
        await expectLater(ask('покупки', call: call), throwsFormatException);
      }
      expect(
        (await ask(
          'покупки',
          call: (name: 'get_summary', arguments: {'query': "a' OR '1'='1"}),
        )).expense,
        0,
      );
      expect((await db.select(db.transactions).get()).length, 13);
    },
  );
}
