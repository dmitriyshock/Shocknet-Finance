import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/models/imports/draft.dart';

import 'payment_allocations.dart';
import 'queries.dart';

export 'payment_allocations.dart' show ProjectedItem;

enum WindowUnit { day, week, month, year, range, all }

DateTime dayOf(DateTime date) => DateTime(date.year, date.month, date.day);
int calendarDays(DateTime start, DateTime end) => DateTime.utc(
  end.year,
  end.month,
  end.day,
).difference(DateTime.utc(start.year, start.month, start.day)).inDays;

/// Calendar boundaries in device time. The end is exclusive even on DST days.
class ReportWindow {
  const ReportWindow._(this.start, this.end, this.unit);
  final DateTime start, end;
  final WindowUnit unit;

  factory ReportWindow.forDate(
    DateTime date, [
    WindowUnit unit = WindowUnit.month,
  ]) {
    final y = date.year, m = date.month, d = date.day;
    return switch (unit) {
      WindowUnit.day => ReportWindow._(
        DateTime(y, m, d),
        DateTime(y, m, d + 1),
        unit,
      ),
      WindowUnit.week => ReportWindow._(
        DateTime(y, m, d - date.weekday + 1),
        DateTime(y, m, d - date.weekday + 8),
        unit,
      ),
      WindowUnit.month => ReportWindow._(
        DateTime(y, m),
        DateTime(y, m + 1),
        unit,
      ),
      WindowUnit.year => ReportWindow._(DateTime(y), DateTime(y + 1), unit),
      WindowUnit.all => ReportWindow._(DateTime(1900), DateTime(2101), unit),
      WindowUnit.range => throw const FormatException('range'),
    };
  }
  factory ReportWindow.range(DateTime from, DateTime through) {
    final start = dayOf(from);
    final end = DateTime(through.year, through.month, through.day + 1);
    if (!start.isBefore(end) ||
        start.year < 1900 ||
        end.isAfter(DateTime(2101))) {
      throw const FormatException('range');
    }
    return ReportWindow._(start, end, WindowUnit.range);
  }
  DateTime get through => DateTime(end.year, end.month, end.day - 1);
  int get days => calendarDays(start, end);
  bool contains(DateTime d) => !d.isBefore(start) && d.isBefore(end);
  ReportWindow shift(int n) {
    if (unit == WindowUnit.all) return this;
    final y = start.year, m = start.month, d = start.day;
    if (unit == WindowUnit.range) {
      return ReportWindow._(
        DateTime(y, m, d + n * days),
        DateTime(y, m, d + (n + 1) * days),
        unit,
      );
    }
    return ReportWindow.forDate(switch (unit) {
      WindowUnit.month => DateTime(y, m + n),
      WindowUnit.year => DateTime(y + n),
      _ => DateTime(y, m, d + n * days),
    }, unit);
  }
}

class ReportFilter {
  const ReportFilter({
    this.accounts = const {},
    this.categories = const {},
    this.exclude = const {},
    this.skipOneOff = false,
    this.subscriptionsOnly = false,
    this.receiptsOnly = false,
    this.query = '',
  });
  final Set<String> accounts, categories, exclude;
  final bool skipOneOff, subscriptionsOnly, receiptsOnly;
  final String query;

  bool allows(String? category, String? parent) =>
      !exclude.contains(category) &&
      !exclude.contains(parent) &&
      (categories.isEmpty ||
          categories.contains(category) ||
          categories.contains(parent));
}

typedef Balance = ({
  String id,
  String name,
  int minor,
  int opening,
  int rawOpening,
  int openingScale,
  String currency,
  int digits,
  bool saving,
});
typedef CategoryInfo = ({
  String id,
  String name,
  String? parent,
  String color,
  String kind,
});
typedef Slice = ({String label, String? category, int minor, int count});
typedef ProductPoint = ({
  String key,
  String label,
  int minor,
  int count,
  int? lastPrice,
  int? firstPrice,
});
typedef ProductPrice = ({
  DateTime date,
  int price,
  String? unit,
  String store,
  String transactionId,
  bool converted,
});

/// Use the price printed on the item, never a partial payment or refund.
/// Precision is exact. Different measures (e.g. pieces and kilograms) must
/// not share a chart, even when the receipt uses the same product name.
({String? unit, int price, bool converted}) comparablePrice(
  int price,
  String? rawUnit,
) {
  final label = rawUnit?.trim();
  final unit = switch (label?.toLowerCase().replaceAll(RegExp(r'\.+$'), '')) {
    null || '' => null,
    'кг' || 'kg' || 'килограмм' || 'килограммы' || 'килограммов' => 'кг',
    'г' || 'гр' || 'g' || 'грамм' || 'граммы' || 'граммов' => 'г',
    'мл' || 'ml' || 'миллилитр' || 'миллилитров' => 'мл',
    'л' || 'l' || 'литр' || 'литра' || 'литров' => 'л',
    'шт' || 'штука' || 'штук' || 'штуки' || 'pcs' || 'pc' => 'шт',
    'уп' || 'упак' || 'упаковка' || 'упаковки' => 'уп',
    _ => label,
  };
  if ((unit == 'г' || unit == 'мл') && price <= MinorUnits.max ~/ 1000) {
    return (
      unit: unit == 'г' ? 'кг' : 'л',
      price: price * 1000,
      converted: true,
    );
  }
  return (unit: unit, price: price, converted: false);
}

typedef Movement = ({
  String id,
  String accountId,
  String account,
  String? destinationId,
  DateTime date,
  String title,
  String? notes,
  FlowKind kind,
  String? categoryId,
  int amount,
  int actualAmount,
  String source,
  bool oneOff,
  bool subscription,
  String? receiptId,
  List<ProjectedItem> details,
});

extension MovementLabels on Movement {
  bool get spending => kind == FlowKind.expense || kind == FlowKind.refund;
  String get key => receiptId ?? id;
  int get expenseMinor => spending ? -amount : 0;
}

class FinanceReport {
  FinanceReport(this.window, this.entries, this.accounts, this.categories);
  final ReportWindow window;
  final List<Movement> entries;
  final List<Balance> accounts;
  final Map<String, CategoryInfo> categories;
  late final int balance = MinorUnits.sum(accounts.map((a) => a.minor));
  late final int income = MinorUnits.sum(
    entries.where((e) => e.kind == FlowKind.income).map((e) => e.amount),
  );
  late final int expense = MinorUnits.sum(entries.map((e) => e.expenseMinor));
  late final int oneOff = MinorUnits.sum(
    entries.where((e) => e.oneOff).map((e) => e.expenseMinor),
  );
  late final int subscriptions = MinorUnits.sum(
    entries.where((e) => e.subscription).map((e) => e.expenseMinor),
  );
  late final int purchases = entries
      .where((e) => e.kind == FlowKind.expense)
      .map((e) => e.key)
      .toSet()
      .length;
  late final int average = purchases == 0
      ? 0
      : MinorUnits.ratio(
          MinorUnits.sum(
            entries
                .where((e) => e.kind == FlowKind.expense)
                .map((e) => -e.amount),
          ),
          1,
          purchases,
        );

  late final List<Slice> categoryTotals = breakdown();
  late final List<Slice> storeTotals = breakdown(merchants: true);
  late final List<ProductPoint> products = _products();

  List<Slice> breakdown({bool merchants = false, bool parents = false}) {
    final sum = <String, int>{};
    final distinct = <String, Set<String>>{};
    final names = <String, String>{};
    void add(String key, String label, int amount, String purchase) {
      sum[key] = MinorUnits.sum([sum[key] ?? 0, amount]);
      (distinct[key] ??= <String>{}).add(purchase);
      names[key] = label;
    }

    for (final e in entries.where((v) => v.spending)) {
      if (merchants) {
        add(normalizeName(e.title), e.title, e.expenseMinor, e.key);
        continue;
      }
      void category(String? id, int amount) {
        final key = (parents ? categories[id]?.parent : null) ?? id ?? '';
        add(key, categories[key]?.name ?? '—', amount, e.key);
      }

      if (e.details.isEmpty) {
        category(e.categoryId, e.expenseMinor);
      } else {
        for (final p in e.details) {
          category(p.item.categoryId ?? e.categoryId, p.amount);
        }
      }
    }
    return [
      for (final k in sum.keys)
        (
          label: names[k]!,
          category: merchants ? null : k,
          minor: sum[k]!,
          count: distinct[k]!.length,
        ),
    ]..sort((a, b) => b.minor.compareTo(a.minor));
  }

  /// Drill-down rows show only their contribution to the selected slice.
  /// The original transaction id and amount still open the whole payment.
  List<Movement> categoryMovements(String id) =>
      _selectedLines(category: id).toList();
  List<Movement> productMovements(String key) =>
      _selectedLines(product: key).toList();

  /// Project each posting once even when several different names match.
  FinanceReport withProduct(String fragment) {
    if (fragment.isEmpty) throw const FormatException('product');
    return FinanceReport(
      window,
      _selectedLines(fragment: fragment).toList(),
      accounts,
      categories,
    );
  }

  Iterable<Movement> _selectedLines({
    String? category,
    String? product,
    String? fragment,
  }) sync* {
    for (final entry in entries.where((e) => e.spending)) {
      if (entry.details.isEmpty) {
        if (category == (entry.categoryId ?? '')) yield entry;
        continue;
      }
      final selected = entry.details
          .where(
            (p) => fragment != null
                ? p.item.normalized.contains(fragment)
                : product != null
                ? p.item.normalized == product
                : (p.item.categoryId ?? entry.categoryId ?? '') == category,
          )
          .toList();
      if (selected.isEmpty) continue;
      final ids = selected
          .map((p) => p.item.categoryId ?? entry.categoryId)
          .toSet();
      yield (
        id: entry.id,
        accountId: entry.accountId,
        account: entry.account,
        destinationId: entry.destinationId,
        date: entry.date,
        title: entry.title,
        notes: entry.notes,
        kind: entry.kind,
        categoryId: ids.length == 1 ? ids.single : null,
        amount: -MinorUnits.sum(selected.map((p) => p.amount)),
        actualAmount: entry.actualAmount,
        source: entry.source,
        oneOff: entry.oneOff,
        subscription: entry.subscription,
        receiptId: entry.receiptId,
        details: selected,
      );
    }
  }

  List<ProductPoint> _products() {
    final sales = <String, Set<String>>{};
    final prices = <String, ({int first, int last, String? unit})>{};
    final mixed = <String>{};
    final sums = <String, int>{};
    final names = <String, String>{};
    final seen = <String>{};
    for (final e in entries.reversed.where((e) => e.spending)) {
      for (final line in e.details) {
        final item = line.item, k = item.normalized;
        names[k] = item.name;
        sums[k] = MinorUnits.sum([sums[k] ?? 0, line.amount]);
        if (e.kind != FlowKind.expense || !seen.add(item.id)) continue;
        (sales[k] ??= <String>{}).add(e.key);
        final printed = item.unitMinor;
        if (printed == null || mixed.contains(k)) continue;
        final normalized = comparablePrice(printed, item.unit);
        final known = prices[k];
        if (known != null && known.unit != normalized.unit) {
          mixed.add(k);
          prices.remove(k);
        } else {
          prices[k] = (
            first: known?.first ?? normalized.price,
            last: normalized.price,
            unit: normalized.unit,
          );
        }
      }
    }
    return [
      for (final k in sums.keys)
        (
          key: k,
          label: names[k]!,
          minor: sums[k]!,
          count: sales[k]?.length ?? 0,
          lastPrice: prices[k]?.last,
          firstPrice: prices[k]?.first,
        ),
    ]..sort((a, b) {
      final c = b.count.compareTo(a.count);
      return c != 0 ? c : b.minor.compareTo(a.minor);
    });
  }

  List<ProductPrice> priceHistory(String key) {
    final points = <ProductPrice>[];
    final seen = <String>{};
    for (final e in entries.reversed.where((e) => e.kind == FlowKind.expense)) {
      for (final detail in e.details) {
        final item = detail.item;
        final printed = item.unitMinor;
        if (item.normalized != key || printed == null || !seen.add(item.id)) {
          continue;
        }
        final normalized = comparablePrice(printed, item.unit);
        points.add((
          date: e.date,
          price: normalized.price,
          unit: normalized.unit,
          store: e.title,
          transactionId: e.id,
          converted: normalized.converted,
        ));
      }
    }
    return points;
  }

  Map<String?, List<ProductPrice>> priceSeries(String key) {
    final series = <String?, List<ProductPrice>>{};
    for (final point in priceHistory(key)) {
      (series[point.unit] ??= []).add(point);
    }
    return series;
  }

  List<({DateTime date, int income, int expense})> timeline() {
    final months = window.days > 93;
    final weeks = window.days > 35 && !months;
    final buckets = <DateTime, ({int income, int expense})>{};
    DateTime key(DateTime d) => months
        ? DateTime(d.year, d.month)
        : weeks
        ? DateTime(d.year, d.month, d.day - d.weekday + 1)
        : dayOf(d);
    if (window.unit != WindowUnit.all) {
      for (
        var d = key(window.start);
        d.isBefore(window.end);
        d = months
            ? DateTime(d.year, d.month + 1)
            : DateTime(d.year, d.month, d.day + (weeks ? 7 : 1))
      ) {
        buckets[d] = (income: 0, expense: 0);
      }
    }
    for (final e in entries) {
      if (e.kind == FlowKind.transfer) continue;
      final k = key(e.date);
      final v = buckets[k] ?? (income: 0, expense: 0);
      buckets[k] = (
        income: v.income + (e.kind == FlowKind.income ? e.amount : 0),
        expense: v.expense + e.expenseMinor,
      );
    }
    return [
      for (final k in buckets.keys.toList()..sort())
        (date: k, income: buckets[k]!.income, expense: buckets[k]!.expense),
    ];
  }

  /// Linear run rate based only on posted, non-exceptional movements. With too
  /// little history or a completed period no extrapolation is shown.
  int? forecast(DateTime now) {
    final regular = entries
        .where(
          (e) =>
              e.kind != FlowKind.transfer && !e.oneOff && !e.date.isAfter(now),
        )
        .toList();
    if (!window.contains(now) ||
        regular.map((e) => e.key).toSet().length < 3 ||
        calendarDays(regular.last.date, regular.first.date) < 6 ||
        window.unit == WindowUnit.all) {
      return null;
    }
    final elapsed = calendarDays(regular.last.date, now) + 1;
    final remaining = calendarDays(now, window.end) - 1;
    if (elapsed < 7 || remaining < 1) return null;
    return MinorUnits.sum([
      balance,
      MinorUnits.ratio(
        MinorUnits.sum(regular.map((e) => e.amount)),
        remaining,
        elapsed,
      ),
    ]);
  }
}

class AnalyticsService {
  AnalyticsService(this.db);
  static final instance = AnalyticsService(AppDB.instance);
  final AppDB db;

  Future<Map<String, CategoryInfo>> categoryMap() async {
    final result = await db.rows('''
      SELECT c.id,c.name,c.parentCategoryID,COALESCE(c.color,p.color) AS color,COALESCE(c.type,p.type) AS kind
      FROM categories c LEFT JOIN categories p ON p.id=c.parentCategoryID
      ORDER BY c.displayOrder,c.name COLLATE NOCASE
    ''');
    return {
      for (final r in result)
        r.read<String>('id'): (
          id: r.read<String>('id'),
          name: r.read<String>('name'),
          parent: r.readNullable<String>('parentCategoryID'),
          color: r.read<String>('color'),
          kind: r.read<String>('kind'),
        ),
    };
  }

  /// Balances reflect the ledger, independent of the reporting category filter.
  /// Never perform a silent 1:1 conversion for a non-ruble account.
  Future<List<Balance>> balances(DateTime before) =>
      currencyBalances(before, currency: 'RUB', digits: 2);

  /// Cash accounts are valued only in the selected native currency. A transfer
  /// from a different one contributes its recorded destination amount.
  Future<List<Balance>> currencyBalances(
    DateTime before, {
    required String currency,
    required int digits,
  }) async {
    final result = await db.rows(
      '''
      WITH movement AS (
        SELECT t.accountID AS a,
          (CASE WHEN t.type='T' THEN -1 ELSE 1 END) * ${RubColumn.posted.atPrecision(digits)} AS v
        FROM transactions t JOIN accounts src ON t.accountID=src.id
        WHERE t.date<? AND t.intervalPeriod IS NULL AND (t.status IS NULL OR t.status NOT IN ('P','V'))
          AND src.currencyId=?
        UNION ALL
        SELECT t.receivingAccountID AS a, COALESCE(${RubColumn.arrival.atPrecision(digits)},${RubColumn.posted.atPrecision(digits)}) AS v
        FROM transactions t JOIN accounts src ON t.accountID=src.id
        WHERE t.date<? AND t.type='T' AND t.intervalPeriod IS NULL AND (t.status IS NULL OR t.status NOT IN ('P','V'))
          AND (src.currencyId=? OR t.valueInDestinyMinor IS NOT NULL)
      )
      SELECT a.id,a.name,a.isSaving,a.iniValueMinor,a.iniValueScale,${RubColumn.opening.atPrecision(digits)} AS opening,
        ${RubColumn.opening.atPrecision(digits)} + COALESCE(SUM(m.v),0) AS balance
      FROM accounts a LEFT JOIN movement m ON a.id=m.a
      WHERE a.currencyId=? AND a.type='money' AND a.date<? AND (a.closingDate IS NULL OR a.closingDate>=?)
      GROUP BY a.id ORDER BY a.displayOrder,a.name
    ''',
      [before, currency, before, currency, currency, before, before],
    );
    return [
      for (final r in result)
        (
          id: r.read<String>('id'),
          name: r.read<String>('name'),
          minor: r.read<int>('balance'),
          opening: r.read<int>('opening'),
          rawOpening: r.read<int>('iniValueMinor'),
          openingScale: r.read<int>('iniValueScale'),
          currency: currency,
          digits: digits,
          saving: r.data['isSaving'] == 1,
        ),
    ];
  }

  Future<FinanceReport> report(
    ReportWindow window, {
    ReportFilter filter = const ReportFilter(),
    DateTime? now,
  }) => db.transaction(() async {
    final categories = await categoryMap();
    final asOf = (now ?? DateTime.now()).add(const Duration(milliseconds: 1));
    final accounts =
        (await balances(window.end.isBefore(asOf) ? window.end : asOf))
            .where(
              (a) => filter.accounts.isEmpty || filter.accounts.contains(a.id),
            )
            .toList();
    final raw = await db.rows(
      '''
      SELECT t.id,t.date,t.accountID,t.receivingAccountID,a.name AS account,t.title,t.notes,
        t.type,COALESCE(sale.categoryID,t.categoryID) AS categoryID,
        ${RubColumn.posted.kopecks} AS valueMinor,l.source,l.merchant,
        COALESCE(ol.one_off,l.one_off) AS one_off,COALESCE(ol.subscription,l.subscription) AS subscription,
        l.kind,l.receipt_id,
        l.refund_of,r.merchant AS shop,ol.receipt_id AS original_receipt,
        COALESCE(sr.merchant,sale.title,ol.merchant) AS original_merchant
      FROM transactions t JOIN accounts a ON t.accountID=a.id
      LEFT JOIN sf_ledger l ON l.tx=t.id
      LEFT JOIN sf_receipts r ON r.id=l.receipt_id
      LEFT JOIN sf_ledger ol ON ol.tx=l.refund_of
      LEFT JOIN transactions sale ON sale.id=l.refund_of
      LEFT JOIN sf_receipts sr ON sr.id=ol.receipt_id
      WHERE t.date>=? AND t.date<? AND a.currencyId='RUB' AND t.type IN ('E','I','T')
        AND t.isHidden=0 AND t.intervalPeriod IS NULL AND (t.status IS NULL OR t.status NOT IN ('P','V'))
      ORDER BY t.date DESC,t.rowid DESC
    ''',
      [window.start, window.end],
    );
    final receiptIds = <String>{
      for (final r in raw)
        for (final key in ['receipt_id', 'original_receipt'])
          if (r.data[key] != null) r.read<String>(key),
    };
    final allocation = PaymentAllocations(db);
    await allocation.load(receiptIds, {
      for (final row in raw)
        if (row.data['refund_of'] != null) row.read<String>('refund_of'),
    });
    final projected = allocation.byTransaction;
    final entries = <Movement>[];
    final search = normalizeName(filter.query);
    for (final r in raw) {
      final id = r.read<String>('id');
      final account = r.read<String>('accountID');
      final receipt = r.readNullable<String>('receipt_id');
      final target = r.readNullable<String>('receivingAccountID');
      final cat = r.readNullable<String>('categoryID');
      final actual = r.read<int>('valueMinor');
      final kind = switch (r.data['type']) {
        'I' => FlowKind.income,
        'T' => FlowKind.transfer,
        _ => actual > 0 ? FlowKind.refund : FlowKind.expense,
      };
      // Linked credits follow the current classification of the sale,
      // including when it took place before the requested period.
      final oneOff = r.data['one_off'] == 1;
      final subscription = r.data['subscription'] == 1;
      if ((filter.skipOneOff && oneOff) ||
          (filter.subscriptionsOnly && !subscription) ||
          (filter.receiptsOnly && receipt == null) ||
          (filter.accounts.isNotEmpty &&
              !filter.accounts.contains(account) &&
              !filter.accounts.contains(target))) {
        continue;
      }
      final title =
          (r.data['original_merchant'] ??
                  r.data['shop'] ??
                  r.data['title'] ??
                  r.data['merchant'] ??
                  categories[cat]?.name ??
                  r.data['account'])
              as String;
      final notes = r.readNullable<String>('notes');
      var parts = projected[id] ?? <ProjectedItem>[];
      if (search.isNotEmpty &&
          !normalizeName(
            '$title ${notes ?? ''} ${categories[cat]?.name ?? ''} ${r.data['account']}'
            " ${r.data['title'] ?? ''} ${r.data['shop'] ?? ''}",
          ).contains(search) &&
          !parts.any(
            (p) =>
                p.item.normalized.contains(search) ||
                normalizeName(categories[p.item.categoryId]?.name ?? '')
                    .contains(search),
          )) {
        continue;
      }
      int amount = actual;
      if (parts.isEmpty) {
        if (!filter.allows(cat, categories[cat]?.parent)) continue;
      } else {
        final sign = kind == FlowKind.refund ? -1 : 1;
        parts = [
          for (final p in parts)
            if (filter.allows(
              p.item.categoryId ?? cat,
              categories[p.item.categoryId ?? cat]?.parent,
            ))
              (item: p.item, amount: p.amount * sign),
        ];
        if (parts.isEmpty) continue;
        amount =
            MinorUnits.sum(parts.map((e) => e.amount)) *
            (kind == FlowKind.income ? 1 : -1);
      }
      entries.add((
        id: id,
        accountId: account,
        destinationId: target,
        date: r.read<DateTime>('date').toLocal(),
        title: title,
        notes: notes,
        kind: kind,
        account: r.read<String>('account'),
        categoryId: cat,
        amount: amount,
        actualAmount: actual,
        source: r.readNullable<String>('source') ?? 'manual',
        oneOff: oneOff,
        subscription: subscription,
        receiptId: receipt,
        details: parts,
      ));
    }
    return FinanceReport(window, entries, accounts, categories);
  });
}
