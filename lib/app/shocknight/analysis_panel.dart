import 'package:intl/intl.dart';
import 'package:monekin/app/accounts/all_accounts_page.dart';
import 'package:monekin/app/budgets/budgets_page.dart';
import 'package:monekin/app/goals/goals_page.dart';
import 'package:monekin/app/stats/stats_page.dart';
import 'package:monekin/app/transactions/list/recurrent_transactions_page.dart';

import 'charts.dart';
import 'components.dart';
import 'operations_panel.dart';
import 'payment_page.dart';

class AnalysisPanel extends StatefulWidget {
  const AnalysisPanel(
    this.db,
    this.revision, {
    super.key,
    required this.onExport,
  });
  final AppDB db;
  final int revision;
  final void Function(ReportWindow, ReportFilter, ReportWindow?) onExport;
  @override
  State<AnalysisPanel> createState() => _AnalysisPanelState();
}

class _AnalysisPanelState extends State<AnalysisPanel> {
  ReportWindow window = ReportWindow.forDate(DateTime.now());
  ReportWindow? comparison;
  ReportFilter filter = const ReportFilter();
  int index = 0;
  late Future<FinanceReport> former = _compare();
  Future<FinanceReport> _compare() =>
      AnalyticsService(widget.db)
          .report(comparison ?? window.shift(-1), filter: filter);
  @override
  void didUpdateWidget(AnalysisPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) former = _compare();
  }

  void changePeriod(ReportWindow value) => setState(() {
    window = value;
    comparison = null;
    former = _compare();
  });
  Future<void> changeFilter() async {
    final result = await selectFilters(context, widget.db, filter);
    if (!mounted || result == null) return;
    setState(() {
      filter = result;
      former = _compare();
    });
  }

  void _open(FinanceReport report, String label, Iterable<Movement> entries) {
    final list = entries.toList();
    if (list.isEmpty) {
      inform(context, t.sf.no_data);
      return;
    }
    RouteUtils.pushRoute(
      MovementsPage(widget.db, label, list, report.categories),
    );
  }

  Future<void> _selectComparison() async {
    final dates = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100, 12, 31),
      initialDateRange: comparison == null
          ? null
          : DateTimeRange(start: comparison!.start, end: comparison!.through),
    );
    if (dates == null || !mounted) return;
    setState(() {
      comparison = ReportWindow.range(dates.start, dates.end);
      former = _compare();
    });
  }

  Widget _comparePanel(FinanceReport report) => FutureBuilder<FinanceReport>(
    future: former,
    builder: (ctx, snap) {
      final prior = snap.data;
      if (prior == null) return const SizedBox.shrink();
      final delta = report.expense - prior.expense;
      return Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionTitle(
              t.sf.period_compare,
              trailing: IconButton(
                tooltip: t.sf.period,
                onPressed: _selectComparison,
                icon: const Icon(Icons.edit_calendar_outlined),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Metric(periodLabel(report.window), report.expense),
                ),
                Expanded(
                  child: InkWell(
                    onTap: () => _open(
                      prior,
                      periodLabel(prior.window),
                      prior.entries.where((e) => e.spending),
                    ),
                    child: Metric(periodLabel(prior.window), prior.expense),
                  ),
                ),
              ],
            ),
            const Divider(height: 24),
            Row(
              children: [
                Expanded(child: Text(t.sf.difference, style: context.caption)),
                Flexible(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Amount(
                      delta,
                      prefix: delta > 0 ? '+' : '',
                      style: context.subhead.copyWith(
                        color: delta > 0
                            ? context.tones.error
                            : context.positive,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );

  void _product(FinanceReport report, ProductPoint product) {
    final prices = report.priceHistory(product.key);
    final records = report.entries.where(
      (e) =>
          e.spending && e.details.any((d) => d.item.normalized == product.key),
    );
    sheet<void>(
      context,
      (ctx) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * .83,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
          children: [
            Text(product.label, style: ctx.heading),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(child: Metric(t.sf.total, product.minor)),
                Expanded(
                  child: Text(
                    t.sf.purchases_count(count: product.count),
                    style: ctx.caption,
                  ),
                ),
              ],
            ),
            if (prices.isNotEmpty) ...[
              const SizedBox(height: 18),
              Text(t.sf.price_history, style: ctx.subhead),
              const SizedBox(height: 12),
              if (prices.length > 1)
                LinePlot(
                  prices.map((e) => e.price).toList(),
                  color: ctx.tones.primary,
                  height: 94,
                ),
              Row(
                children: [
                  if (prices.length > 1)
                    Expanded(
                      child: Metric(
                        DateFormat('dd.MM.yy').format(prices.first.date),
                        prices.first.price,
                      ),
                    ),
                  Expanded(
                    child: Metric(
                      DateFormat('dd.MM.yy').format(prices.last.date),
                      prices.last.price,
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 20),
            Text(t.sf.purchases, style: ctx.subhead),
            for (final e in records)
              MovementTile(
                e,
                report.categories,
                onTap: () {
                  Navigator.pop(ctx);
                  showPayment(widget.db, e.id);
                },
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _overview(FinanceReport report) {
    final forecast = report.forecast(DateTime.now());
    return [
      SpendingPanel(
        report,
        onCategory: (s) => _open(
          report,
          s.label,
          report.entries.where(
            (e) =>
                e.spending && e.matchesCategory(s.category!, report.categories),
          ),
        ),
      ),
      Panel(
        child: Row(
          children: [
            Expanded(child: Metric(t.sf.average, report.average)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t.sf.purchases, style: context.caption),
                  const SizedBox(height: 5),
                  Text('${report.purchases}', style: context.subhead),
                ],
              ),
            ),
          ],
        ),
      ),
      ActivityChart(
        report,
        onDay: (from, to) => _open(
          report,
          dateLabel(from),
          report.entries.where(
            (e) => !e.date.isBefore(from) && e.date.isBefore(to),
          ),
        ),
      ),
      if (window.unit != WindowUnit.all) _comparePanel(report),
      Panel(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            SettingRow(
              Icons.subscriptions_outlined,
              t.sf.subscriptions,
              () => _open(
                report,
                t.sf.subscriptions,
                report.entries.where((e) => e.subscription),
              ),
              trailing: Amount(report.subscriptions),
            ),
            SettingRow(
              Icons.push_pin_outlined,
              t.sf.one_offs,
              () => _open(
                report,
                t.sf.one_offs,
                report.entries.where((e) => e.oneOff),
              ),
              trailing: Amount(report.oneOff),
            ),
            SettingRow(
              Icons.repeat_rounded,
              t.sf.recurring,
              () => RouteUtils.pushRoute(const RecurrentTransactionPage()),
            ),
          ],
        ),
      ),
      if (window.contains(DateTime.now()) && window.unit != WindowUnit.all)
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(t.sf.forecast, style: context.subhead),
              if (forecast != null) Amount(forecast, style: context.heading),
              const SizedBox(height: 6),
              Text(
                forecast == null ? t.sf.forecast_empty : t.sf.forecast_info,
                style: context.caption,
              ),
            ],
          ),
        ),
      Panel(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            SettingRow(
              Icons.account_balance_wallet_outlined,
              t.sf.accounts,
              () => RouteUtils.pushRoute(const AllAccountsPage()),
              trailing: Amount(report.balance),
            ),
            for (final a in report.accounts)
              ListTile(
                title: Text(a.name),
                trailing: Amount(a.minor, style: context.caption),
                onTap: () => _open(
                  report,
                  a.name,
                  report.entries.where(
                    (e) => e.accountId == a.id || e.destinationId == a.id,
                  ),
                ),
              ),
            SettingRow(
              Icons.pie_chart_outline_rounded,
              t.sf.budget,
              () => RouteUtils.pushRoute(const BudgetsPage()),
            ),
            SettingRow(
              Icons.flag_outlined,
              t.sf.goals,
              () => RouteUtils.pushRoute(const GoalsPage()),
            ),
            SettingRow(
              Icons.insights_rounded,
              t.sf.more_stats,
              () => RouteUtils.pushRoute(const StatsPage()),
            ),
          ],
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tabs = [t.sf.overview, t.sf.merchants, t.sf.items];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text(t.sf.analysis, style: context.heading)),
              IconButton(
                onPressed: changeFilter,
                icon: const Icon(Icons.tune_rounded),
                tooltip: t.sf.filters,
              ),
              IconButton(
                onPressed: () => widget.onExport(window, filter, comparison),
                icon: const Icon(Icons.ios_share_rounded),
                tooltip: t.sf.export,
              ),
            ],
          ),
          PeriodControl(window, changePeriod),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              spacing: 6,
              children: [
                for (final (i, label) in tabs.indexed)
                  ChoiceChip(
                    label: Text(label),
                    selected: i == index,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => index = i),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: ReportPanel(
              widget.db,
              window,
              filter,
              revision: widget.revision,
              (ctx, report) {
                if (index == 0) {
                  return ListView(
                    padding: const EdgeInsets.only(bottom: 24),
                    children: [
                      for (final panel in _overview(report))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: panel,
                        ),
                    ],
                  );
                }
                final count = index == 1
                    ? report.storeTotals.length
                    : report.products.length;
                if (count == 0) {
                  return EmptyNotice(
                    index == 1
                        ? Icons.store_outlined
                        : Icons.shopping_bag_outlined,
                    t.sf.no_data,
                    index == 1 ? t.sf.no_expenses : t.sf.no_purchases,
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: count,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, i) {
                    final store = index == 1 ? report.storeTotals[i] : null;
                    final product = index == 2 ? report.products[i] : null;
                    final label = store?.label ?? product!.label;
                    final minor = store?.minor ?? product!.minor;
                    return Panel(
                      padding: EdgeInsets.zero,
                      radius: 16,
                      child: ListTile(
                        onTap: () => store == null
                            ? _product(report, product!)
                            : _open(
                                report,
                                label,
                                report.entries.where(
                                  (e) =>
                                      e.spending &&
                                      normalizeName(e.title) ==
                                          normalizeName(label),
                                ),
                              ),
                        leading: IconBubble(
                          store == null
                              ? Icons.shopping_bag_outlined
                              : Icons.storefront_outlined,
                          color: Palette.hues[i % Palette.hues.length],
                        ),
                        title: Text(
                          label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.subhead.copyWith(fontSize: 15),
                        ),
                        subtitle: Text(
                          t.sf.purchases_count(
                            count: store?.count ?? product!.count,
                          ),
                          style: context.caption,
                        ),
                        trailing: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.sizeOf(context).width * .29,
                          ),
                          child: Amount(
                            minor,
                            style: context.subhead.copyWith(fontSize: 15),
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
