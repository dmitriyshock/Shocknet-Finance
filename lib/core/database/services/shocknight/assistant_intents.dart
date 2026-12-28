import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/core/services/shocknight/model_request.dart';
import 'package:monekin/core/services/shocknight/receipt_parser.dart';

import 'analytics_service.dart';

String isoDay(DateTime d) => d.toIso8601String().substring(0, 10);

const toolDescriptions = {
  'get_transactions':
      'Show matching operations with dates and amounts locally.',
  'get_summary': 'Expenses, income, category breakdown. Use for totals, recommendations, regular vs exceptional spending.',
  'get_categories': 'List local categories and their expense totals.',
  'get_receipts': 'List receipts for the selected period or store.',
  'get_receipt_items': 'Search specific receipt lines by product. The sum applies only to matching items.',
  'compare_periods': 'Compare two ranges. start and end are the later period. from and through are the earlier one.',
  'search_transactions':
      'Find operations by merchant, description, account or category.',
  'get_budgets': 'Active ruble-denominated spending limits.',
  'get_recurring_expenses':
      'Show recurring templates and subscriptions separately.',
  'get_product_statistics':
      'Most frequently purchased items, frequency and net spending by product.',
  'create_transaction': 'Propose entries parsed by the device solely from the user’s own command. Requires user review. Never saves.',
  'update_transaction':
      'Find editable operations for the user to review. Never saves.',
  'delete_transaction': 'Find possible deletions. The user must open a specific operation and confirm.',
  'categorize_transaction':
      'Find operations the user can re-categorize. Never changes the ledger.',
  'generate_report': 'Generate a local income, expense and merchant report.',
};

const editTools = {
  'create_transaction',
  'update_transaction',
  'delete_transaction',
  'categorize_transaction',
};
const _arguments = {
  'start': {
    'type': 'string',
    'description':
        'First day YYYY-MM-DD. Omit dates to use the selected period.',
  },
  'end': {'type': 'string', 'description': 'Last day YYYY-MM-DD, inclusive.'},
  'from': {
    'type': 'string',
    'description': 'First day of earlier period YYYY-MM-DD.',
  },
  'through': {
    'type': 'string',
    'description': 'Last day of earlier period YYYY-MM-DD.',
  },
  'category': {
    'type': 'string',
    'description': 'Exact category in Russian e.g. Продукты, Бензин, Питание на работе. Omit for a product or store search.',
  },
  'query': {
    'type': 'string',
    'description': 'A literal store or transaction description in the original language. For a product line use product instead.',
  },
  'product': {
    'type': 'string',
    'description': 'Match only individual product lines, even in a comparison. Russian fragment, e.g. кревет. Omit for whole baskets.',
  },
  'skipOneOff': {
    'type': 'boolean',
    'description': 'Exclude exceptional one-off expenses.',
  },
  'subscriptionsOnly': {
    'type': 'boolean',
    'description': 'Only payments marked as subscriptions.',
  },
};

bool _allows(String name, String arg) =>
    name != 'create_transaction' &&
    (arg != 'product' ||
        (!editTools.contains(name) &&
            name != 'get_budgets' &&
            name != 'get_recurring_expenses')) &&
    (name == 'compare_periods' || (arg != 'from' && arg != 'through'));

final List<JsonObject> financeSchemas = [
  for (final entry in toolDescriptions.entries)
    {
      'name': entry.key,
      'description': entry.value,
      'parameters': {
        'type': 'object',
        'additionalProperties': false,
        'properties': {
          for (final p in _arguments.entries)
            if (_allows(entry.key, p.key)) p.key: p.value,
        },
      },
    },
];

typedef Intent = ({
  String name,
  ReportWindow window,
  ReportWindow? previous,
  String query,
  String category,
  String product,
  bool skipOneOff,
  bool subscriptionsOnly,
});

/// Shared validator for online function calls and on-device commands. No
/// executable SQL, internal identifiers or monetary values are model arguments.
Intent checkCall(FunctionCall call, ReportWindow selected) {
  final args = call.arguments, tool = call.name;
  if (!toolDescriptions.containsKey(tool)) throw const FormatException('tool');
  for (final e in args.entries) {
    final def = _arguments[e.key];
    if (def == null || !_allows(tool, e.key)) {
      throw const FormatException('parameter');
    }
    if (def['type'] == 'boolean') {
      if (e.value is! bool) throw const FormatException('boolean');
    } else {
      final s = e.value;
      if (s is! String ||
          s.length > 120 ||
          s.trim().isEmpty ||
          cleanText(s) != s) {
        throw const FormatException('text');
      }
    }
  }
  DateTime parse(String key) {
    final value = args[key];
    if (value is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
      throw const FormatException('date');
    }
    final p = value.split('-').map(int.parse).toList();
    return checkedDate(p[0], p[1], p[2]);
  }

  ReportWindow? dates(String a, String b) =>
      args.containsKey(a) || args.containsKey(b)
      ? ReportWindow.range(parse(a), parse(b))
      : null;
  final period = dates('start', 'end') ?? selected;
  final query = args['query'] as String? ?? '';
  // Older providers used query to select a product. In a combined
  // request, product selects lines and query restricts the merchant.
  final legacyProduct =
      !args.containsKey('product') && tool == 'get_receipt_items';
  final product = args['product'] as String? ?? (legacyProduct ? query : '');
  if (product.isNotEmpty && normalizeName(product).isEmpty) {
    throw const FormatException('product');
  }
  return (
    name: tool,
    window: period,
    previous: dates('from', 'through'),
    query: legacyProduct ? '' : query,
    product: product,
    category: args['category'] as String? ?? '',
    skipOneOff: args['skipOneOff'] == true,
    subscriptionsOnly: args['subscriptionsOnly'] == true,
  );
}

const _months = [
  'январ',
  'феврал',
  'март',
  'апрел',
  'ма',
  'июн',
  'июл',
  'август',
  'сентябр',
  'октябр',
  'ноябр',
  'декабр',
];
final _monthsRe = RegExp(
  r'(?<![а-я])(январ[ьяе]|феврал[ьяе]|март[ае]?|апрел[ьяе]|ма[йяе]|июн[ьяе]|июл[ьяе]|август[ае]?|сентябр[ьяе]|октябр[ьяе]|ноябр[ьяе]|декабр[ьяе])(?![а-я])(?:\s+(20\d\d|19\d\d))?',
);

const _knownCategories = <String, String>{
  'на работе|на работу|в офисе|столов': 'Питание на работе',
  'продукт|продовольств|бакалея и еда': 'Продукты',
  'топлив|бензин|заправк|азс': 'Бензин',
  'родител|родствен|родным': 'Переводы родственникам',
  'стр[иы]ж|парикмах|барбер': 'Стрижка',
  'такси': 'Такси',
  'подписк': 'Подписки',
  'ресторан|кафе': 'Кафе и рестораны',
  'здоровь': 'Здоровье',
  'общественн.+транспорт': 'Общественный транспорт',
  'бытов.+хими': 'Бытовая химия',
  'спорт': 'Спорт',
  'одежд': 'Одежда',
  'ремонт авто': 'Ремонт автомобиля',
  'подарк': 'Подарки',
  'электроник': 'Электроника',
  'зарплат': 'Зарплата',
  'еду|еда|питани': 'Еда',
};

String? commandTool(String text) {
  final q = normalizeName(text);
  if (RegExp(
    '^(пожалуйста )?(добавь|запиши|записать|добавить|создай|внеси|создать|add|create) ',
  ).hasMatch(q)) {
    return 'create_transaction';
  }
  if (RegExp('^(пожалуйста )?(удали|удалить|убери|delete) ').hasMatch(q)) {
    return 'delete_transaction';
  }
  if (RegExp(
    '^(пожалуйста )?(измени категори|перенеси в категори|категоризируй|смени категори|categorize)',
  ).hasMatch(q)) {
    return 'categorize_transaction';
  }
  if (RegExp('^(пожалуйста )?(измени|поменяй|обнови|исправь|update|edit) ')
      .hasMatch(q)) {
    return 'update_transaction';
  }
  return null;
}

Intent localIntent(String text, ReportWindow selected, DateTime now) {
  final q = normalizeName(text);
  if (q.isEmpty || text.length > 4000) throw const FormatException('question');
  bool has(String pattern) => RegExp(pattern).hasMatch(q);
  var period = selected;
  ReportWindow? previous;
  final months = _monthsRe.allMatches(q).take(2).toList();
  ReportWindow month(RegExpMatch m, {int? fallbackYear}) {
    final index = _months.indexWhere((s) => m[1]!.startsWith(s)) + 1;
    final year =
        int.tryParse(m[2] ?? '') ??
        fallbackYear ??
        (index > now.month ? now.year - 1 : now.year);
    return ReportWindow.forDate(DateTime(year, index));
  }

  final compare = has('сравн|сопостав|разниц|compare| против ');
  if (months.isNotEmpty) {
    period = month(months.last);
    if (months.length == 2) {
      previous = month(
        months.first,
        fallbackYear: int.tryParse(months.last[2] ?? ''),
      );
      if (months.first[2] == null &&
          months.last[2] != null &&
          previous.start.month == 12 &&
          period.start.month == 1) {
        previous = ReportWindow.forDate(DateTime(period.start.year - 1, 12));
      } else if (months.first[2] != null && months.last[2] == null) {
        period = month(
          months.last,
          fallbackYear:
              previous.start.year +
              (previous.start.month == 12 && period.start.month == 1 ? 1 : 0),
        );
      }
      if (previous.start.isAfter(period.start)) {
        final saved = period;
        period = previous;
        previous = saved;
      }
      if (!compare) {
        period = ReportWindow.range(previous.start, period.through);
        previous = null;
      }
    }
  } else if (has(
    'за все время|всю историю|все операции|все покупки|все переводы',
  )) {
    period = ReportWindow.forDate(now, WindowUnit.all);
  } else if (has('вчера|сегодня|за день')) {
    period = ReportWindow.forDate(
      DateTime(
        now.year,
        now.month,
        now.day -
            (has('позавчера')
                ? 2
                : has('вчера')
                ? 1
                : 0),
      ),
      WindowUnit.day,
    );
  } else if (has('недел|месяц|за год|году|прошлый год|20[0-9]{2} год')) {
    final unit = has('недел')
        ? WindowUnit.week
        : has('месяц')
        ? WindowUnit.month
        : WindowUnit.year;
    final year = RegExp(r'(20\d\d) год').firstMatch(q)?[1];
    period = ReportWindow.forDate(
      year == null ? now : DateTime(int.parse(year)),
      unit,
    );
    if (has('прошл|предыдущ') && !compare) {
      period = period.shift(has('позапрошл') ? -2 : -1);
    }
  }
  final command = commandTool(text);
  final shop = RegExp(
    '(?<![а-яa-z])(ozon|озон|wildberries|вайлдберриз|яндекс маркет|пятероч|магнит|лент[аеуы]|перекресток)',
  ).firstMatch(q);
  final product = RegExp(
    'кревет|молок|творог|йогурт|хлеб|колбас|яблок|помидор|банан|куриц|огур|картоф|апельсин|кофе|сыр|шоколад|яйц|сметан|масло|фарш|говядин|свинин|лосос|гречк|спагетти',
  ).firstMatch(q);
  final quoted = RegExp('[«"“]([^"»”]{1,120})[»"”]').firstMatch(text)?[1];
  final category = shop == null && product == null && quoted == null
      ? _knownCategories.entries
                .where((e) => has('(?:^| )(?:${e.key})'))
                .firstOrNull
                ?.value ??
            ''
      : '';
  String query = quoted ?? product?[0] ?? shop?[0] ?? '';
  final isProduct =
      product != null ||
      has('товар|позици.+чек|наименован') ||
      (quoted != null &&
          RegExp(r'(?:на |за )[«"“]', caseSensitive: false).hasMatch(text));
  final search = has(
    'найди|покажи|все операции|список|перевод|операци|покупк.+ в ',
  );
  if (query.isEmpty && category.isEmpty && (search || isProduct)) {
    final m = RegExp(
      r'(?:магазин[ае]? |товар |операции по |найди |покупки в )(.{2,64})$',
    ).firstMatch(q);
    if (m != null &&
        !RegExp('все |часто|чаще|покупаю|период|операци|расход|чек|перевод')
            .hasMatch(m[1]!)) {
      query = m[1]!;
    }
  }
  final tool =
      command ??
      (compare
          ? 'compare_periods'
          : has('бюджет|лимит')
          ? 'get_budgets'
          : has('регулярн|повторяющ|периодическ')
          ? 'get_recurring_expenses'
          : has('чаще|частот|популярн|статистик.+товар')
          ? 'get_product_statistics'
          : isProduct
          ? 'get_receipt_items'
          : has('чек')
          ? 'get_receipts'
          : has('отчет|по магазинам')
          ? 'generate_report'
          : has('категори')
          ? 'get_categories'
          : search
          ? (query.isNotEmpty || category.isNotEmpty
                ? 'search_transactions'
                : 'get_transactions')
          : 'get_summary');
  final linesOnly =
      isProduct &&
      !editTools.contains(tool) &&
      tool != 'get_budgets' &&
      tool != 'get_recurring_expenses';
  final item = linesOnly && (product != null || quoted != null || shop == null)
      ? query
      : '';
  if (linesOnly) query = shop?[0] ?? '';
  if (query.startsWith('лент') && shop != null) query = 'лент';
  return (
    name: tool,
    window: period,
    previous: previous,
    product: item,
    category: category,
    query: query,
    skipOneOff: has(
      'без .*(разов|крупн)|исключ.+(разов|крупн)|без разов|без крупн',
    ),
    subscriptionsOnly: has('подписк'),
  );
}
