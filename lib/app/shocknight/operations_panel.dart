import 'dart:async';

import 'package:monekin/app/transactions/list/recurrent_transactions_page.dart';
import 'package:monekin/app/transactions/list/transactions.page.dart';

import 'components.dart';
import 'entry_editor.dart';
import 'payment_page.dart';

class ReportPanel extends StatefulWidget {
  const ReportPanel(
    this.db,
    this.window,
    this.filter,
    this.builder, {
    super.key,
    this.revision = 0,
  });
  final AppDB db;
  final ReportWindow window;
  final ReportFilter filter;
  final int revision;
  final Widget Function(BuildContext, FinanceReport) builder;
  @override
  State<ReportPanel> createState() => _ReportPanelState();
}

class _ReportPanelState extends State<ReportPanel> {
  late Future<FinanceReport> data = _read();
  Future<FinanceReport> _read() =>
      AnalyticsService(widget.db).report(widget.window, filter: widget.filter);
  @override
  void didUpdateWidget(ReportPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.db != widget.db ||
        oldWidget.revision != widget.revision ||
        oldWidget.window != widget.window ||
        oldWidget.filter != widget.filter) {
      data = _read();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<FinanceReport>(
    future: data,
    builder: (ctx, snap) {
      if (snap.hasError) {
        return Center(
          child: EmptyNotice(
            Icons.error_outline,
            t.sf.attention,
            t.sf.error,
            action: OutlinedButton(
              onPressed: () => setState(() {
                data = _read();
              }),
              child: Text(t.sf.retry),
            ),
          ),
        );
      }
      if (!snap.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      return widget.builder(context, snap.requireData);
    },
  );
}

Future<ReportFilter?> selectFilters(
  BuildContext context,
  AppDB db,
  ReportFilter initial,
) async {
  final service = AnalyticsService(db);
  final categories = await service.categoryMap();
  final accounts = await service.balances(DateTime.now());
  if (!context.mounted) return null;
  bool skip = initial.skipOneOff,
      subs = initial.subscriptionsOnly,
      receipts = initial.receiptsOnly;
  var excluded = initial.exclude.isNotEmpty;
  final include = {...initial.categories};
  final except = {...initial.exclude};
  final selected = {...initial.accounts};
  return sheet<ReportFilter>(
    context,
    (ctx) => StatefulBuilder(
      builder: (ctx, update) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * .83,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 12, 8),
                child: SectionTitle(
                  t.sf.filters,
                  action: t.sf.reset,
                  onTap: () => Navigator.pop(ctx, const ReportFilter()),
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                  children: [
                    Text(t.sf.accounts, style: ctx.subhead),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final a in accounts)
                          FilterChip(
                            label: Text(a.name),
                            selected: selected.contains(a.id),
                            onSelected: (v) => update(() {
                              if (v) {
                                selected.add(a.id);
                              } else {
                                selected.remove(a.id);
                              }
                            }),
                          ),
                      ],
                    ),
                    SwitchListTile.adaptive(
                      title: Text(t.sf.exclude_large),
                      contentPadding: EdgeInsets.zero,
                      value: skip,
                      onChanged: (v) => update(() => skip = v),
                    ),
                    SwitchListTile.adaptive(
                      title: Text(t.sf.subscriptions),
                      contentPadding: EdgeInsets.zero,
                      value: subs,
                      onChanged: (v) => update(() => subs = v),
                    ),
                    SwitchListTile.adaptive(
                      title: Text(t.sf.receipts),
                      contentPadding: EdgeInsets.zero,
                      value: receipts,
                      onChanged: (v) => update(() => receipts = v),
                    ),
                    const Divider(),
                    SwitchListTile.adaptive(
                      title: Text(t.sf.exclude_categories),
                      contentPadding: EdgeInsets.zero,
                      value: excluded,
                      onChanged: (v) => update(() => excluded = v),
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final c in categories.values)
                          FilterChip(
                            label: Text(c.name),
                            selected: (excluded ? except : include).contains(
                              c.id,
                            ),
                            onSelected: (v) => update(() {
                              final set = excluded ? except : include;
                              if (v) {
                                set.add(c.id);
                              } else {
                                set.remove(c.id);
                              }
                            }),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(
                      ctx,
                      ReportFilter(
                        categories: excluded ? {} : include,
                        exclude: excluded ? except : {},
                        accounts: selected,
                        skipOneOff: skip,
                        subscriptionsOnly: subs,
                        receiptsOnly: receipts,
                        query: initial.query,
                      ),
                    ),
                    child: Text(t.sf.apply),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

class OperationsPanel extends StatefulWidget {
  const OperationsPanel(
    this.db,
    this.revision, {
    super.key,
    required this.onStatement,
    required this.onExport,
  });
  final AppDB db;
  final int revision;
  final VoidCallback onStatement;
  final void Function(ReportWindow, ReportFilter, FlowKind?) onExport;
  @override
  State<OperationsPanel> createState() => _OperationsPanelState();
}

class _OperationsPanelState extends State<OperationsPanel> {
  final search = TextEditingController();
  Timer? debounce;
  ReportWindow window = ReportWindow.forDate(DateTime.now(), WindowUnit.all);
  ReportFilter filter = const ReportFilter();
  FlowKind? kind;
  @override
  void dispose() {
    search.dispose();
    debounce?.cancel();
    super.dispose();
  }

  void applyText(String text) {
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 260), () {
      if (!mounted) return;
      setState(
        () => filter = ReportFilter(
          accounts: filter.accounts,
          categories: filter.categories,
          exclude: filter.exclude,
          skipOneOff: filter.skipOneOff,
          receiptsOnly: filter.receiptsOnly,
          subscriptionsOnly: filter.subscriptionsOnly,
          query: text,
        ),
      );
    });
  }

  void menu() => sheet<void>(
    context,
    (ctx) => SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SettingRow(Icons.file_upload_outlined, t.sf.statement, () {
            Navigator.pop(ctx);
            widget.onStatement();
          }),
          SettingRow(Icons.ios_share_rounded, t.sf.export, () {
            Navigator.pop(ctx);
            widget.onExport(window, filter, kind);
          }),
          SettingRow(Icons.autorenew_rounded, t.sf.recurring, () {
            Navigator.pop(ctx);
            RouteUtils.pushRoute(const RecurrentTransactionPage());
          }),
          SettingRow(Icons.format_list_bulleted_rounded, t.sf.advanced, () {
            Navigator.pop(ctx);
            RouteUtils.pushRoute(const TransactionsPage());
          }),
          const SizedBox(height: 12),
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.pageColor,
      floatingActionButton: FloatingActionButton(
        heroTag: 'add-operation',
        tooltip: t.sf.new_entry,
        foregroundColor: Palette.navy,
        backgroundColor: Palette.mint,
        onPressed: () => enterPayment(context, widget.db),
        child: const Icon(Icons.add_rounded),
      ),
      body: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(t.sf.transactions, style: context.heading),
                ),
                IconButton(
                  onPressed: () async {
                    final v = await selectFilters(context, widget.db, filter);
                    if (v == null || !mounted) return;
                    search.text = v.query;
                    setState(() => filter = v);
                  },
                  icon: const Icon(Icons.tune_rounded),
                  tooltip: t.sf.filters,
                ),
                IconButton(
                  onPressed: menu,
                  icon: const Icon(Icons.more_horiz_rounded),
                  tooltip: t.sf.more,
                ),
              ],
            ),
            const SizedBox(height: 6),
            TextField(
              controller: search,
              onChanged: applyText,
              decoration:
                  fieldDecoration(
                    context,
                    t.sf.search,
                    icon: Icons.search_rounded,
                  ).copyWith(
                    labelStyle: context.caption,
                    fillColor: context.panelColor,
                    suffixIcon: filter.query.isEmpty
                        ? null
                        : IconButton(
                            onPressed: () {
                              search.clear();
                              applyText('');
                            },
                            icon: const Icon(Icons.close_rounded),
                          ),
                  ),
            ),
            PeriodControl(window, (v) => setState(() => window = v)),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 6,
                children: [
                  for (final k in <FlowKind?>[null, ...FlowKind.values])
                    ChoiceChip(
                      label: Text(k == null ? t.sf.all : flowTitle(k)),
                      showCheckmark: false,
                      selected: kind == k,
                      onSelected: (_) => setState(() => kind = k),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ReportPanel(
                widget.db,
                window,
                filter,
                revision: widget.revision,
                (ctx, report) {
                  final entries = report.entries
                      .where((e) => kind == null || kind == e.kind)
                      .toList();
                  if (entries.isEmpty) {
                    return ListView(
                      children: [
                        EmptyNotice(
                          Icons.manage_search_rounded,
                          t.sf.nothing_found,
                          t.sf.empty_search,
                          action: TextButton(
                            onPressed: () {
                              search.clear();
                              setState(() {
                                filter = const ReportFilter();
                                kind = null;
                                window = ReportWindow.forDate(
                                  DateTime.now(),
                                  WindowUnit.all,
                                );
                              });
                            },
                            child: Text(t.sf.reset),
                          ),
                        ),
                      ],
                    );
                  }
                  return ListView.builder(
                    padding: const EdgeInsets.only(bottom: 84),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemCount: entries.length,
                    itemBuilder: (context, index) {
                      final e = entries[index];
                      final top =
                          index == 0 ||
                          dayOf(e.date) != dayOf(entries[index - 1].date);
                      final last =
                          index + 1 == entries.length ||
                          dayOf(e.date) != dayOf(entries[index + 1].date);
                      const radius = Radius.circular(20);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (top)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 10,
                                horizontal: 3,
                              ),
                              child: Text(
                                dateLabel(e.date),
                                style: context.caption.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          Material(
                            color: context.panelColor,
                            clipBehavior: Clip.antiAlias,
                            borderRadius: BorderRadius.vertical(
                              top: top ? radius : Radius.zero,
                              bottom: last ? radius : Radius.zero,
                            ),
                            child: MovementTile(
                              e,
                              report.categories,
                              showDate: false,
                              onTap: () => showPayment(widget.db, e.id),
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
