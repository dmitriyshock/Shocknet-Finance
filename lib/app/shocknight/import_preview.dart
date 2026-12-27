import 'package:monekin/core/database/services/shocknight/category_matcher.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';

import 'cloud_ui.dart';
import 'components.dart';
import 'entry_editor.dart';

Future<bool> previewDrafts(
  BuildContext context,
  AppDB db,
  List<FinanceDraft> drafts, {
  String? title,
  String? warning,
}) async {
  if (drafts.isEmpty) throw const FormatException('empty');
  final matcher = await CategoryMatcher.load(db);
  final classified = drafts.map(matcher.classify).toList();
  if (!context.mounted) return false;
  if (classified.length == 1 &&
      warning == null &&
      classified.first.source != DraftSource.bank) {
    return enterPayment(context, db, draft: classified.single);
  }
  final batch = await Navigator.push<BatchResult>(
    context,
    MaterialPageRoute(
      builder: (ctx) =>
          ImportPreview(db, classified, title: title, warning: warning),
    ),
  );
  if (batch == null || !context.mounted) return false;
  final added = batch.entries
      .where(
        (e) => e.state == ImportState.imported || e.state == ImportState.linked,
      )
      .length;
  final review = batch.entries
      .where((e) => e.state == ImportState.review)
      .length;
  inform(
    context,
    t.sf.import_results(
      n: added,
      check: review,
      skip: batch.entries.length - added - review,
    ),
  );
  return true;
}

class ImportPreview extends StatefulWidget {
  const ImportPreview(
    this.db,
    this.drafts, {
    super.key,
    this.title,
    this.warning,
  });
  final AppDB db;
  final List<FinanceDraft> drafts;
  final String? title, warning;
  @override
  State<ImportPreview> createState() => _ImportPreviewState();
}

class _ImportPreviewState extends State<ImportPreview> {
  late final drafts = widget.drafts.toList();
  late final selected = <int>{
    for (final (i, d) in drafts.indexed)
      if (valid(d) && !d.needsReview && !d.ambiguousTotal) i,
  };
  Map<String, CategoryInfo> categories = {};
  Map<String, String> accounts = {};
  bool saving = false;
  bool valid(FinanceDraft d) {
    try {
      if (d.kind == FlowKind.transfer && d.accountId == null) return false;
      d.validate(confirmed: true);
      return true;
    } on FormatException {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final cats = await AnalyticsService(widget.db).categoryMap();
    final list = await widget.db.rows(
      "SELECT id,name FROM accounts WHERE type='money' AND currencyId='RUB'",
    );
    if (mounted) {
      setState(() {
        categories = cats;
        accounts = {
          for (final row in list)
            row.read<String>('id'): row.read<String>('name'),
        };
      });
    }
  }

  Future<void> edit(int i) async {
    final next = await editDraft(context, widget.db, draft: drafts[i]);
    if (next == null || !mounted) return;
    setState(() {
      drafts[i] = next;
      selected.add(i);
    });
  }

  void toggle(int i) {
    if (!valid(drafts[i])) {
      edit(i);
      return;
    }
    setState(() {
      if (!selected.remove(i)) selected.add(i);
    });
  }

  Future<void> submit() async {
    if (saving || selected.isEmpty) return;
    final items = [
      for (int i = 0; i < drafts.length; i++)
        if (selected.contains(i)) drafts[i],
    ];
    final mismatched = items
        .where((d) => d.ambiguousTotal || d.needsReview)
        .length;
    if (mismatched > 0 &&
        !await confirmAction(
          context,
          t.sf.check_total,
          '${t.sf.selected_n(n: mismatched)}. ${t.sf.uncertain}.',
          action: t.sf.proceed,
        )) {
      return;
    }
    if (!mounted) return;
    setState(() => saving = true);
    try {
      final batch = await LedgerService(widget.db)
          .saveBatch(items, confirmed: true);
      if (mounted) Navigator.pop(context, batch);
    } catch (e) {
      if (!mounted) return;
      setState(() => saving = false);
      inform(context, reasonFor(e));
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: PageFrame(
      widget.title ?? t.sf.review_import,
      body: saving
          ? BusyBody(t.sf.import)
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
              itemCount: drafts.length + 1,
              itemBuilder: (ctx, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.warning != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Text(
                              widget.warning!,
                              style: TextStyle(color: ctx.tones.error),
                            ),
                          ),
                        Text(t.sf.review_batch, style: ctx.caption),
                        if (widget.warning == null &&
                            drafts.any(
                              (d) => d.needsReview || d.ambiguousTotal,
                            ))
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              t.sf.pending_review,
                              style: ctx.caption.copyWith(
                                color: ctx.tones.tertiary,
                              ),
                            ),
                          ),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                t.sf.selected_n(n: selected.length),
                                style: ctx.subhead,
                              ),
                            ),
                            TextButton(
                              onPressed: () => setState(() {
                                if (selected.isNotEmpty) {
                                  selected.clear();
                                } else {
                                  selected.addAll([
                                    for (final (i, d) in drafts.indexed)
                                      if (valid(d)) i,
                                  ]);
                                }
                              }),
                              child: Text(
                                selected.isEmpty
                                    ? t.sf.select_all
                                    : t.sf.deselect,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }
                final i = index - 1;
                final d = drafts[i];
                final category = categories[d.categoryId];
                final ok = valid(d);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: Panel(
                    onTap: () => edit(i),
                    padding: const EdgeInsets.fromLTRB(0, 12, 16, 12),
                    child: Row(
                      children: [
                        Checkbox(
                          value: selected.contains(i),
                          onChanged: (_) => toggle(i),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      d.merchant,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: ctx.subhead.copyWith(fontSize: 15),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Amount(
                                      d.kind == FlowKind.transfer
                                          ? d.totalMinor
                                          : d.signedMinor,
                                      style: ctx.subhead.copyWith(fontSize: 16),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 5),
                              Text(
                                [
                                  dateLabel(d.date, time: !d.dateOnly),
                                  flowTitle(d.kind),
                                  ?category?.name,
                                  ?accounts[d.accountId],
                                ].join(' · '),
                                style: ctx.caption,
                              ),
                              if (!ok || d.ambiguousTotal || d.needsReview)
                                Text(
                                  !ok
                                      ? (d.kind == FlowKind.transfer
                                            ? t.sf.select_destination
                                            : t.sf.invalid)
                                      : d.ambiguousTotal
                                      ? t.sf.check_total
                                      : t.sf.uncertain,
                                  style: ctx.caption.copyWith(
                                    color: ok && !d.ambiguousTotal
                                        ? ctx.tones.primary
                                        : ctx.tones.error,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
      bottom: saving
          ? null
          : FilledButton(
              onPressed: selected.isEmpty ? null : submit,
              child: Text(t.sf.import_selected),
            ),
    ),
  );
}
