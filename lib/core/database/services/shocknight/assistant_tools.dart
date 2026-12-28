import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/model_request.dart';
import 'package:monekin/core/services/shocknight/voice_parser.dart';

import 'analytics_service.dart';
import 'assistant_intents.dart';
import 'category_matcher.dart';
import 'queries.dart';

typedef AnswerRow = ({
  String title,
  int? minor,
  int? count,
  String? tx,
  String? detail,
});

AnswerRow _row(
  String title,
  int? minor, {
  int? count,
  String? tx,
  String? detail,
}) => (title: title, minor: minor, count: count, tx: tx, detail: detail);

/// A result can contain local navigation links and *uncommitted* drafts.
/// The only data eligible for optional interpretation is [aggregate].
class ToolAnswer {
  const ToolAnswer(
    this.intent,
    this.rows, {
    this.expense,
    this.income,
    this.balance,
    this.purchases,
    this.previousExpense,
    this.previousIncome,
    this.average,
    this.drafts = const [],
    this.partial = false,
    this.recurring = 0,
  });
  final Intent intent;
  final List<AnswerRow> rows;
  final int? expense,
      income,
      balance,
      purchases,
      previousExpense,
      previousIncome,
      average;
  final List<FinanceDraft> drafts;
  final bool partial;
  final int recurring;

  bool get change => editTools.contains(intent.name);
  bool get categorized =>
      ['get_summary', 'get_categories'].contains(intent.name);
  bool get interpretable => !change && expense != null;
  JsonObject aggregate() {
    if (!interpretable) throw const FormatException('private');
    return {
      'unit': 'RUB kopecks',
      'period': [isoDay(intent.window.start), isoDay(intent.window.through)],
      'expense': expense,
      if (income != null) 'income': income,
      if (purchases != null) 'purchases': purchases,
      if (average != null) 'average': average,
      if (previousExpense != null)
        'previousPeriod': [
          isoDay((intent.previous ?? intent.window.shift(-1)).start),
          isoDay((intent.previous ?? intent.window.shift(-1)).through),
        ],
      if (previousExpense != null) 'previousExpense': previousExpense,
      if (previousIncome != null) 'previousIncome': previousIncome,
      if (intent.skipOneOff) 'withoutOneOffs': true,
      if (categorized)
        'topCategories': [
          for (final r in rows.where((r) => r.minor != 0).take(6))
            {
              'category': String.fromCharCodes(r.title.runes.take(60)),
              'expense': r.minor,
            },
        ],
    };
  }
}

class AssistantTools {
  AssistantTools(this.db) : analytics = AnalyticsService(db);
  final AppDB db;
  final AnalyticsService analytics;
  Future<ToolAnswer> answer(
    String question,
    ReportWindow selected, {
    FunctionCall? call,
    Intent? localRead,
    bool omitOneOff = false,
    DateTime? clock,
  }) async {
    final now = clock ?? DateTime.now();
    final device = localIntent(question, selected, now);
    if (localRead != null &&
        (call != null ||
            editTools.contains(localRead.name) ||
            !toolDescriptions.containsKey(localRead.name))) {
      throw const FormatException('read_only');
    }
    var intent =
        localRead ?? (call == null ? device : checkCall(call, selected));
    if (omitOneOff && !editTools.contains(intent.name)) {
      intent = (
        name: intent.name,
        window: intent.window,
        previous: intent.previous,
        query: intent.query,
        product: intent.product,
        category: intent.category,
        skipOneOff: true,
        subscriptionsOnly: intent.subscriptionsOnly,
      );
    }
    if (editTools.contains(intent.name) &&
        intent.name != commandTool(question)) {
      throw const FormatException('explicit_command_required');
    }
    // A provider cannot turn a write into a read with different semantics,
    // supply new prices or add its own target identifiers.
    if (commandTool(question) != null) intent = device;
    if (intent.name == 'create_transaction') {
      final accounts = await analytics.balances(now);
      final result = VoiceParser(
        accounts: {for (final a in accounts) a.id: a.name},
      ).parse(question, now: now, source: DraftSource.assistant);
      final matcher = await CategoryMatcher.load(db);
      return ToolAnswer(
        intent,
        const [],
        drafts: result.drafts.map(matcher.classify).toList(),
        partial: result.unresolved.isNotEmpty,
      );
    }
    return db.transaction(() async {
      final w = intent.window;
      if (intent.name == 'get_budgets') {
        final rub = await db.firstRow(
          "SELECT 1 FROM userSettings WHERE settingKey='preferredCurrency' AND settingValue='RUB'",
        );
        if (rub == null) throw const FormatException('currency');
        final data = await db.rows(
          '''
          SELECT name,${RubColumn.budget.kopecks} AS limitAmountMinor,intervalPeriod FROM budgets
          WHERE (startDate IS NULL OR startDate<?) AND (endDate IS NULL OR endDate>=?)
          ORDER BY name
        ''',
          [w.end, w.start],
        );
        return ToolAnswer(intent, [
          for (final row in data)
            _row(
              row.read<String>('name'),
              row.read<int>('limitAmountMinor'),
              detail: row.readNullable<String>('intervalPeriod'),
            ),
        ]);
      }
      final categories = await analytics.categoryMap();
      final name = normalizeName(intent.category);
      final ids = <String>{
        for (final c in categories.values)
          if (normalizeName(c.name) == name) c.id,
      };
      if (name == 'продукты' && ids.contains('2_2')) {
        // Fresh installations use sibling food subcategories in the two-level
        // Monekin taxonomy. Restaurants and meals at work remain independent.
        for (final id in ['2_3', '2_4', '2_5', '2_6', '2_7', '2_8', '2_9']) {
          if (categories[id]?.parent == '2') ids.add(id);
        }
      }
      final product = normalizeName(intent.product);
      if (intent.product.isNotEmpty && product.isEmpty) {
        throw const FormatException('product');
      }
      var query = normalizeName(intent.query);
      if (name.isNotEmpty && ids.isEmpty) {
        if (query.isNotEmpty) throw const FormatException('category');
        query = name;
      }
      final isOzon = ['ozon', 'озон'].contains(query);
      final merchantOnly =
          query.isNotEmpty &&
          (product.isNotEmpty ||
              intent.name == 'get_product_statistics' ||
              intent.name == 'get_receipt_items');
      final filter = ReportFilter(
        categories: ids,
        skipOneOff: intent.skipOneOff,
        subscriptionsOnly:
            intent.subscriptionsOnly || intent.name == 'get_recurring_expenses',
        receiptsOnly: intent.name == 'get_receipts',
        query: merchantOnly || isOzon ? '' : query,
      );
      Future<FinanceReport> report(ReportWindow period) async {
        var r = await analytics.report(period, filter: filter, now: now);
        if (isOzon || merchantOnly) {
          // A matching product or category is not evidence that the whole
          // purchase was made in the requested store.
          final ozon = RegExp(r'(^| )(ozon|озон)( |$)');
          r = FinanceReport(
            r.window,
            r.entries.where((e) {
              final title = normalizeName(e.title);
              return isOzon ? ozon.hasMatch(title) : title.contains(query);
            }).toList(),
            r.accounts,
            r.categories,
          );
        }
        return product.isEmpty ? r : r.withProduct(product);
      }

      final r = await report(w);
      final list = r.entries;
      switch (intent.name) {
        case 'get_recurring_expenses':
          final templates = await db.rows(
            '''
            SELECT COALESCE(t.title,c.name,a.name) AS label,${RubColumn.posted.kopecks} AS valueMinor,t.intervalPeriod,t.intervalEach
            FROM transactions t JOIN accounts a ON t.accountID=a.id
            LEFT JOIN categories c ON c.id=t.categoryID
            WHERE t.type='E' AND t.intervalPeriod IS NOT NULL AND a.currencyId='RUB'
              AND t.isHidden=0 AND (t.status IS NULL OR t.status!='V')
              AND (t.endDate IS NULL OR t.endDate>=?) AND (t.remainingTransactions IS NULL OR t.remainingTransactions>0)
              AND t.date<? ORDER BY t.date
          ''',
            [w.start, w.end],
          );
          return ToolAnswer(
            intent,
            [
              for (final e in templates)
                _row(
                  e.read<String>('label'),
                  -e.read<int>('valueMinor'),
                  count: e.read<int>('intervalEach'),
                  detail: e.read<String>('intervalPeriod'),
                ),
              for (final e in list)
                _row(e.title, e.expenseMinor, tx: e.id, detail: isoDay(e.date)),
            ],
            recurring: templates.length,
            expense: r.expense,
          );
        case 'get_transactions':
        case 'get_receipts':
        case 'update_transaction':
        case 'categorize_transaction':
        case 'delete_transaction':
        case 'search_transactions':
          final seen = <String>{};
          final receipts = intent.name == 'get_receipts';
          final sums = <String, int>{};
          if (receipts) {
            for (final e in list) {
              sums[e.key] = (sums[e.key] ?? 0) + e.amount;
            }
          }
          return ToolAnswer(
            intent,
            [
              for (final e in list)
                if (!receipts || seen.add(e.key))
                  _row(
                    e.title,
                    receipts ? sums[e.key] : e.amount,
                    tx: e.id,
                    detail: isoDay(e.date),
                  ),
            ],
            expense: r.expense,
            income: r.income,
            purchases: r.purchases,
          );
        case 'get_product_statistics':
        case 'get_receipt_items':
          final products = r.products.toList()
            ..sort(
              (a, b) => a.count == b.count
                  ? b.minor.compareTo(a.minor)
                  : b.count.compareTo(a.count),
            );
          final purchases = {
            for (final e in list)
              if (e.kind == FlowKind.expense && e.details.isNotEmpty) e.key,
          };
          return ToolAnswer(
            intent,
            [
              for (final e in products)
                _row(
                  e.label,
                  e.minor,
                  count: e.count,
                  tx: list
                      .where(
                        (v) => v.details.any((i) => i.item.normalized == e.key),
                      )
                      .firstOrNull
                      ?.id,
                ),
            ],
            expense: MinorUnits.sum(products.map((p) => p.minor)),
            purchases: purchases.length,
          );
        case 'compare_periods':
          if (w.unit == WindowUnit.all && intent.previous == null) {
            throw const FormatException('comparison');
          }
          final prior = await report(intent.previous ?? w.shift(-1));
          return ToolAnswer(
            intent,
            const [],
            expense: r.expense,
            income: product.isEmpty ? r.income : null,
            previousExpense: prior.expense,
            previousIncome: product.isEmpty ? prior.income : null,
          );
        case 'get_summary':
        case 'get_categories':
        case 'generate_report':
          final stores = intent.name == 'generate_report';
          final totals = stores ? r.storeTotals : r.categoryTotals;
          final unfiltered =
              query.isEmpty &&
              product.isEmpty &&
              ids.isEmpty &&
              !intent.skipOneOff &&
              !intent.subscriptionsOnly;
          return ToolAnswer(
            intent,
            [
              for (final p in totals) _row(p.label, p.minor, count: p.count),
              if (intent.name == 'get_categories')
                for (final c in categories.values)
                  if (c.kind != 'I' &&
                      (ids.isEmpty || ids.contains(c.id)) &&
                      !totals.any((p) => p.category == c.id))
                    _row(c.name, 0, count: 0),
            ],
            expense: r.expense,
            income: r.income,
            balance: unfiltered ? r.balance : null,
            purchases: r.purchases,
            average: r.purchases == 0 ? null : r.average,
          );
        default:
          throw const FormatException('unsupported_tool');
      }
    });
  }
}
