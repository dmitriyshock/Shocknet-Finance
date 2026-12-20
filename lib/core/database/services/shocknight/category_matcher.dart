import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'queries.dart';

/// Stored matching rules are literal fragments. Do not execute user input as
/// regular expressions. The same file can be classified with one lookup snapshot.
class CategoryMatcher {
  CategoryMatcher._(this.rules, this.learned, this.eligible);

  final List<SfRule> rules;
  final Map<String, String> learned;
  final Map<String, String> eligible;

  static Future<CategoryMatcher> load(AppDB db) async {
    final rules = await db.select(db.sfRules).get();
    rules.sort((a, b) {
      final priority = b.priority.compareTo(a.priority);
      return priority != 0
          ? priority
          : b.pattern.length.compareTo(a.pattern.length);
    });
    final learned = await db.rows(
      'SELECT target,normalized,category_id FROM sf_corrections ORDER BY changed,rowid',
    );
    final types = await db.rows('''
      SELECT c.id, COALESCE(c.type, p.type) AS kind FROM categories c
      LEFT JOIN categories p ON p.id=c.parentCategoryID
    ''');
    return CategoryMatcher._(
      rules,
      {
        for (final row in learned)
          '${row.data['target']}:${row.data['normalized']}': row.read<String>(
            'category_id',
          ),
      },
      {
        for (final row in types)
          row.read<String>('id'): row.read<String>('kind'),
      },
    );
  }

  static Future<void> addRule(
    AppDB db,
    String target,
    String input,
    String categoryId, {
    int priority = 100,
  }) async {
    final pattern = normalizeName(input);
    if (pattern.isEmpty || pattern.length > 160) {
      throw const FormatException('pattern');
    }
    await db.writeSql(
      db.sfRules,
      '''
      INSERT INTO sf_rules (id,target,pattern,category_id,priority) VALUES(?,?,?,?,?)
      ON CONFLICT(target,pattern) DO UPDATE SET category_id=excluded.category_id,priority=excluded.priority
    ''',
      [newId(), target, pattern, categoryId, priority],
    );
  }

  static Future<void> remember(
    AppDB db,
    String target,
    String input,
    String? previous,
    String chosen,
  ) async {
    if (previous == chosen || normalizeName(input).isEmpty) return;
    await db.writeSql(
      db.sfCorrections,
      '''
      INSERT INTO sf_corrections(id,target,normalized,previous_id,category_id,changed)
      VALUES(?,?,?,?,?,?)
    ''',
      [newId(), target, normalizeName(input), previous, chosen, utcNow()],
    );
  }

  bool allowed(String? id, FlowKind kind) =>
      eligible[id] == 'B' ||
      eligible[id] == (kind == FlowKind.income ? 'I' : 'E');

  String? userChoice(FinanceDraft d, {LineItem? item}) {
    final merchant = normalizeName(d.merchant);
    final target = {
      if (item != null) 'item': item.normalized,
      'merchant': merchant,
      if (d.kind == FlowKind.income)
        'sender': merchant
      else
        'recipient': merchant,
      'description': normalizeName(d.notes ?? ''),
    };
    for (final rule in rules) {
      if ((target[rule.target]?.contains(rule.pattern) ?? false) &&
          allowed(rule.categoryId, d.kind)) {
        return rule.categoryId;
      }
    }
    for (final e in target.entries) {
      final choice = learned['${e.key}:${e.value}'];
      if (allowed(choice, d.kind)) return choice;
    }
    return null;
  }

  String? suggest(FinanceDraft d, {LineItem? item}) {
    if (d.kind == FlowKind.transfer) return null;
    final user = userChoice(d, item: item);
    if (user != null) return user;
    final title = normalizeName(d.merchant);
    final line = item?.normalized ?? title;
    String? match(Map<String, String> terms, String text) {
      for (final e in terms.entries) {
        if (!allowed(e.key, d.kind)) continue;
        if (e.value.split('|').any((word) => ' $text '.contains(' $word'))) {
          return e.key;
        }
      }
      return null;
    }

    if (d.kind == FlowKind.income) return match(_income, title);
    // Product dictionaries take precedence over a store's general category.
    // Unknown items inherit the merchant when it identifies a business type.
    return match(_terms, line) ?? match(_stores, title) ?? match(_terms, title);
  }

  FinanceDraft classify(FinanceDraft d) {
    if (d.kind == FlowKind.transfer) return d.copyWith(categoryId: null);
    String? safe(String? id) => allowed(id, d.kind) ? id : null;
    final fallback =
        safe('18') ??
        eligible.keys.where((id) => allowed(id, d.kind)).firstOrNull;
    final items = [
      for (final item in d.items)
        item.copyWith(
          categoryId:
              safe(item.categoryId) ??
              suggest(d, item: item) ??
              safe(d.categoryId) ??
              fallback,
        ),
    ];
    final amounts = <String, int>{};
    for (final item in items) {
      if (item.categoryId != null) {
        amounts.update(
          item.categoryId!,
          (n) => n + item.totalMinor,
          ifAbsent: () => item.totalMinor,
        );
      }
    }
    final main = amounts.entries.isEmpty
        ? null
        : amounts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    return d.copyWith(
      categoryId:
          safe(d.categoryId) ?? userChoice(d) ?? main ?? suggest(d) ?? fallback,
      items: items,
    );
  }

  static const _income = {
    '10': 'зарплат|заработн|аванс|salary',
    '11': 'подар|дарение',
    '12': 'продаж',
    '13': 'дивиденд|проценты',
    '15': 'преми|бонус',
    '17': 'займ|кредит',
  };
  static const _stores = {
    '2_2': 'пятероч|pyateroch|pyateroc|магнит|magnit|лента|lenta|перекрест|perekrest|вкусвилл|ашан|metro|самокат|яндекс лавка|лавка|дикси|светофор|продукт',
    '3_4': 'ozon|озон|яндекс маркет|yandex market|wildberries|вайлдберриз|маркетплейс|алиэкспресс|aliexpress|мегамаркет',
    '5_2': 'лукойл|lukoil|газпромнефть|gazpromneft|роснефть|татнефть|азс',
    '2_1': 'вкусно и точка|додо пицца|kfc|ростикс|бургер кинг|яндекс еда|delivery club|ресторан|кофейня|кафе',
    '5_7': 'яндекс такси|yandex taxi|yandex go|яндекс го|ситимобил',
    '1_2': 'аптека|апрель аптека|ригла|инвитро',
  };
  static const _terms = {
    '2_10': 'на работе|на работу|в офисе|столов',
    '6_6': 'средство для|порошок стирал|стиральн|для посуд|гель для стир|моющ|фейри|fairy|доместос|чистящ|кондиционер для белья|губки|пакеты для мусора|туалетная бумага|бытовая химия',
    '1_4': 'парикмах|подстриг|стриж|барбер|постриг',
    '1_1': 'шампун|дезодорант|зубная паст|косметик|маникюр|мыло|крем для',
    '1_3': 'спорт|фитнес|бассейн|тренажер',
    '1_2': 'лекарств|медицин|врач|клиник|стоматол|аптек|здоров',
    '2_4': 'кревет|рыба|рыбу|рыбн|мидии|лосос|форел|тунец|семга|кальмар|морепродукт|скумбр|сельд|минтай|икра',
    '2_3': 'куриц|курин|курят|мяс|говядин|баранин|индей|свинин|фарш|окорок|колбас|сосиск|цыплен|птиц|бекон|ветчин',
    '2_5': 'молок|молоч|йогурт|кефир|творог|сыр |сыра |сырок|сметан|масло слив|сливки|ряженк',
    '2_6': 'картоф|помидор|огур|томат|морков|капуст|лук |яблок|груш|банан|мандарин|апельсин|виноград|зелень|овощ|фрукт|авокадо|ягод|кабач',
    '2_7': 'хлеб|батон|греч|макарон|рис |крупа|мука|сахар|соль |масло раст|масло подсол|овсян|спагет|лапша|булка|бакале',
    '2_8': 'чай |сок |напит|лимонад|минерал|морс|вода |воды |кофе зерн|кофе раст|пиво|квас',
    '2_9': 'шоколад|конфет|печень|морожен|торт|пирожн|сладост|вафл|мармелад|пряник',
    '2_1':
        'обед|ужин|завтрак|кафе|ресторан|кофе |пицц|бургер|роллы|доставка еды',
    '2_2': 'продукт|бакал|яйц|пельмен|супермаркет',
    '3_2': 'электроник|смартфон|компьютер|ноутбук|наушник|планшет',
    '3_3': 'одежд|обув|кроссов|платье|рубашк|джинс|футболк|носки|куртка',
    '4_5': 'подписк|яндекс плюс|yandex plus|netflix|spotify|chatgpt|кинопоиск',
    '4': 'кино|театр|концерт|развлечен',
    '5_7': 'такси|taxi',
    '5_6': 'авторемонт|ремонт авто|ремонт машин|автосервис|ремонт двигател',
    '5_5': 'автомой|мойка авто|шиномонтаж|техобслуж|замена масла|обслуживание авто',
    '5_2': 'заправ|бензин|топлив|азс|аи 9|аи9|дизел|дт ',
    '5_1': 'метро|автобус|троллейбус|электричк|трамва|проезд|общественный транспорт',
    '5_3': 'парков|платная дорога',
    '6_1': 'аренд|квартплат',
    '6_4': 'интернет',
    '6_5': 'связь|мобильн|мтс|мегафон|билайн',
    '8': 'корм для|зоомагазин|ветеринар',
    '11': 'подар|букет|цветы',
    '19': 'маме|папе|жене|родител|сыну|дочери|родственник',
    '20': 'непредвиденн|экстренн',
  };
}
