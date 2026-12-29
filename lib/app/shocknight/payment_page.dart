import 'package:monekin/app/transactions/details/transaction_details.page.dart';
import 'package:monekin/core/database/services/shocknight/ledger_links.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/payment_allocations.dart';
import 'package:monekin/core/database/services/shocknight/refund_links.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';

import 'components.dart';
import 'entry_editor.dart';
import 'refund_link_page.dart';

Future<void> showPayment(AppDB db, String tx) async {
  if (!await LedgerLinks(db).hasLink(tx)) {
    // Preserve the original precision, debt, tags, recurrence and FX fields
    // of records created by the upstream application.
    final legacy = await TransactionService.instance
        .getTransactionById(tx)
        .first;
    if (legacy != null) {
      await RouteUtils.pushRoute(
        TransactionDetailsPage(transaction: legacy, heroTag: null),
      );
    }
    return;
  }
  await RouteUtils.pushRoute(PaymentPage(db, tx));
}

class PaymentPage extends StatefulWidget {
  const PaymentPage(this.db, this.tx, {super.key, this.from});
  final String? from;
  final AppDB db;
  final String tx;
  @override
  State<PaymentPage> createState() => _PaymentPageState();
}

typedef _ReceiptView = ({
  FinanceDraft draft,
  Map<String, CategoryInfo> categories,
  Map<String, String> accounts,
  List<SfItem> items,
  String? receiptId,
  RefundPosting? refund,
  List<RefundPosting> linked,
});

class _PaymentPageState extends State<PaymentPage> {
  late final ledger = LedgerService(widget.db);
  late final links = RefundLinks(widget.db);
  late Future<_ReceiptView> details = _load();
  Future<_ReceiptView> _load() async {
    final db = widget.db;
    final draft = await ledger.draftFor(widget.tx);
    final categories = await AnalyticsService(db).categoryMap();
    final names = {
      for (final row in await db.rows('SELECT id,name FROM accounts'))
        row.read<String>('id'): row.read<String>('name'),
    };
    final receiptId = (await db.firstRow(
      'SELECT receipt_id FROM sf_ledger WHERE tx=?',
      [widget.tx],
    ))?.readNullable<String>('receipt_id');
    final items = <SfItem>[
      if (receiptId != null)
        for (final r in await db.rows(
          'SELECT * FROM sf_items WHERE receipt_id=? ORDER BY rowid',
          [receiptId],
        ))
          db.sfItems.map(r.data),
    ];
    return (
      draft: draft,
      categories: categories,
      accounts: names,
      items: items,
      receiptId: receiptId,
      refund: draft.kind == FlowKind.refund && draft.payments.length < 2
          ? await links.credit(widget.tx)
          : null,
      linked: draft.kind == FlowKind.expense
          ? await links.forPurchase(widget.tx)
          : const <RefundPosting>[],
    );
  }

  void refresh() {
    if (mounted) {
      setState(() {
        details = _load();
      });
    }
  }

  Future<void> _related(String id) async {
    if (id == widget.from) {
      Navigator.pop(context);
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PaymentPage(widget.db, id, from: widget.tx),
      ),
    );
    refresh();
  }

  Future<void> _connect(RefundPosting posting) async {
    final success = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => RefundLinkPage(widget.db, posting)),
    );
    if (!mounted) return;
    if (success == true) inform(context, t.sf.refund_linked);
    refresh();
  }

  Future<void> _disconnect(RefundPosting posting) async {
    final ok = await confirmAction(
      context,
      t.sf.unlink_refund,
      t.sf.unlink_prompt,
      action: t.sf.unlink_refund,
    );
    if (!mounted || !ok) return;
    try {
      await links.disconnect(posting);
      if (mounted) inform(context, t.sf.refund_unlinked);
    } catch (error) {
      if (mounted) inform(context, reasonFor(error));
    }
    refresh();
  }

  Future<void> _delete(_ReceiptView data) async {
    final ok = await confirmAction(
      context,
      data.receiptId == null ? t.sf.delete_question : t.sf.delete_receipt,
      t.sf.delete_hint,
      action: t.sf.remove,
      danger: true,
    );
    if (!ok || !mounted) return;
    try {
      if (data.receiptId != null) {
        await ledger.removeReceipt(data.receiptId!);
      } else {
        await ledger.removePayment(widget.tx);
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) inform(context, reasonFor(e));
    }
  }

  Future<void> _changeItem(
    SfItem item,
    Map<String, CategoryInfo> categories,
  ) async {
    final id = await categoryPicker(context, categories, item.categoryId);
    if (id == null || !mounted) return;
    await ledger.setItemCategory(item.id, id);
    if (mounted) inform(context, t.sf.learned);
    refresh();
  }

  Future<void> _refund(FinanceDraft d) async {
    try {
      final options = await PaymentAllocations.refundable(widget.db, widget.tx);
      if (!mounted) return;
      if (options.isEmpty) {
        inform(context, t.sf.refund_max);
        return;
      }
      final tx = options.length == 1
          ? options.single.tx
          : await choose<String>(context, t.sf.refund_part, {
              for (final o in options)
                o.tx: '${o.name} · ${MinorUnits.rub(o.available)}',
            });
      if (tx == null || !mounted) return;
      final option = options.firstWhere((o) => o.tx == tx);
      final selected = option.lines.isEmpty
          ? <ProjectedItem>[]
          : await sheet<List<ProjectedItem>>(
              context,
              (_) => _RefundGoods(option, split: d.payments.length > 1),
            );
      if (selected == null || !mounted) return;
      final amount = selected.isEmpty
          ? option.available
          : MinorUnits.sum(selected.map((p) => p.amount));
      final items = <LineItem>[
        for (final p in selected)
          LineItem(
            name: p.item.name,
            normalizedName: p.item.normalized,
            totalMinor: p.amount,
            categoryId: p.item.categoryId,
            quantityMicros: p.amount == p.item.allocatedMinor
                ? p.item.qtyMicros
                : null,
            unit: p.item.unit,
            priceMinor: p.item.unitMinor,
          ),
      ];
      await enterPayment(
        context,
        widget.db,
        refundLimit: option.available,
        draft: FinanceDraft(
          merchant: d.merchant,
          totalMinor: amount,
          date: DateTime.now(),
          accountId: option.accountId,
          source: DraftSource.manual,
          kind: FlowKind.refund,
          refundOf: option.tx,
          categoryId: items.length == 1
              ? items.single.categoryId
              : d.categoryId,
          oneOff: d.oneOff,
          subscription: d.subscription,
          items: items,
          receipt: items.isNotEmpty,
        ),
      );
      refresh();
    } catch (e) {
      if (mounted) inform(context, reasonFor(e));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_ReceiptView>(
    future: details,
    builder: (ctx, snap) {
      final v = snap.data;
      if (v == null) {
        return PageFrame(
          t.sf.movement,
          body: snap.hasError
              ? Center(child: Text(t.sf.changed))
              : const Center(child: CircularProgressIndicator()),
        );
      }
      final d = v.draft;
      final cat = v.categories[d.categoryId];
      final split = d.payments.length > 1;
      final hidden = PrivateModeService.instance.hidden;
      Widget pair(String key, String? value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Text(key, style: context.caption)),
            Expanded(
              child: Text(
                value ?? '—',
                textAlign: TextAlign.end,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );
      return PageFrame(
        d.hasReceipt ? t.sf.receipt_detail : t.sf.movement,
        actions: [
          if (!split)
            IconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: t.sf.edit,
              onPressed: () async {
                if (await enterPayment(context, widget.db, tx: widget.tx)) {
                  refresh();
                }
              },
            ),
          IconButton(
            onPressed: () => _delete(v),
            icon: Icon(Icons.delete_outline_rounded, color: ctx.tones.error),
            tooltip: t.sf.remove,
          ),
        ],
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
          children: [
            Panel(
              child: Column(
                children: [
                  IconBubble(
                    d.hasReceipt
                        ? Icons.receipt_long_rounded
                        : categoryIcon(d.categoryId),
                    color: categoryColor(cat),
                    size: 52,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    d.merchant,
                    style: ctx.subhead,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 4),
                  Amount(
                    d.signedMinor,
                    style: ctx.heading.copyWith(fontSize: 32),
                  ),
                  Text(
                    dateLabel(d.date, time: !d.dateOnly, year: true),
                    style: ctx.caption,
                  ),
                  const Divider(height: 28),
                  pair(t.sf.source, sourceTitle(d.source.name)),
                  pair(t.sf.movement, flowTitle(d.kind)),
                  if (cat != null) pair(t.sf.category, cat.name),
                  if (!split) pair(t.sf.account, v.accounts[d.accountId]),
                  if (d.destinationId != null)
                    pair(t.sf.account_to, v.accounts[d.destinationId]),
                  for (final pay in d.payments)
                    pair(
                      v.accounts[pay.accountId] ?? t.sf.account,
                      hidden ? '•••••' : MinorUnits.rub(pay.amountMinor),
                    ),
                  if (d.discountMinor > 0)
                    pair(
                      t.sf.discount,
                      hidden ? '•••••' : MinorUnits.rub(d.discountMinor),
                    ),
                  if (d.paymentMethod != null) pair(t.sf.fee, d.paymentMethod),
                  if (d.notes != null) pair(t.sf.note, d.notes),
                  if (d.inn != null) pair(t.sf.inn, d.inn),
                  if (d.fn != null) pair(t.sf.fn, d.fn),
                  if (d.fd != null) pair(t.sf.fd, d.fd),
                  if (d.fp != null) pair(t.sf.fp, d.fp),
                  if (d.oneOff || d.subscription)
                    Chip(
                      label: Text(d.oneOff ? t.sf.one_off : t.sf.subscription),
                    ),
                ],
              ),
            ),
            if (d.hasReceipt) ...[
              const SizedBox(height: 20),
              SectionTitle('${t.sf.items} · ${v.items.length}'),
              const SizedBox(height: 10),
              Panel(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  children: [
                    if (v.items.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Text(t.sf.no_lines, style: ctx.caption),
                      ),
                    for (final item in v.items)
                      ListTile(
                        title: Text(
                          item.name,
                          style: ctx.subhead.copyWith(fontSize: 14),
                        ),
                        subtitle: Text(
                          [
                            if (item.qtyMicros != null)
                              '${rawQuantity(item.qtyMicros)} ${item.unit ?? ''}'
                                  .trim(),
                            if (item.unitMinor != null && !hidden)
                              MinorUnits.rub(item.unitMinor!),
                            if (item.discountMinor > 0 && !hidden)
                              '−${MinorUnits.rub(item.discountMinor)}',
                            v.categories[item.categoryId]?.name ??
                                t.sf.uncategorized,
                          ].join(' · '),
                          style: ctx.caption,
                        ),
                        onTap: () => _changeItem(item, v.categories),
                        trailing: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.sizeOf(ctx).width * .29,
                          ),
                          child: Amount(
                            item.allocatedMinor,
                            style: ctx.subhead.copyWith(fontSize: 14),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (v.refund case final posting?) ...[
              const SizedBox(height: 18),
              if (posting.original == null)
                OutlinedButton.icon(
                  onPressed: () => _connect(posting),
                  icon: const Icon(Icons.link_rounded),
                  label: Text(t.sf.link_refund, textAlign: TextAlign.center),
                )
              else ...[
                OutlinedButton.icon(
                  onPressed: () => _related(posting.original!),
                  icon: const Icon(Icons.receipt_long_outlined),
                  label: Text(t.sf.pick_purchase, textAlign: TextAlign.center),
                ),
                TextButton(
                  onPressed: () => _disconnect(posting),
                  child: Text(t.sf.unlink_refund),
                ),
              ],
            ],
            if (v.linked.isNotEmpty) ...[
              const SizedBox(height: 18),
              SectionTitle(t.sf.refund_links),
              const SizedBox(height: 10),
              Panel(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  children: [
                    for (final row in v.linked)
                      ListTile(
                        title: Text(
                          row.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${dateLabel(row.date)} · ${row.account}',
                              style: context.caption,
                            ),
                            Amount(
                              row.signedMinor,
                              prefix: '+',
                              style: context.subhead,
                            ),
                          ],
                        ),
                        onTap: () => _related(row.id),
                        trailing: const Icon(Icons.chevron_right_rounded),
                      ),
                  ],
                ),
              ),
            ],
            if (d.kind == FlowKind.expense) ...[
              const SizedBox(height: 18),
              OutlinedButton.icon(
                onPressed: () => _refund(d),
                icon: const Icon(Icons.undo_rounded),
                label: Text(t.sf.refund),
              ),
            ],
          ],
        ),
      );
    },
  );
}

class MovementsPage extends StatelessWidget {
  const MovementsPage(
    this.db,
    this.title,
    this.entries,
    this.categories, {
    super.key,
  });
  final AppDB db;
  final String title;
  final List<Movement> entries;
  final Map<String, CategoryInfo> categories;
  @override
  Widget build(BuildContext context) => PageFrame(
    title,
    body: ListView.builder(
      padding: const EdgeInsets.all(14),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final e = entries[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Panel(
            padding: EdgeInsets.zero,
            radius: 16,
            child: MovementTile(
              e,
              categories,
              onTap: () async {
                await showPayment(db, e.id);
                if (context.mounted) Navigator.maybePop(context);
              },
            ),
          ),
        );
      },
    ),
  );
}

class _RefundGoods extends StatefulWidget {
  const _RefundGoods(this.option, {required this.split});
  final RefundOption option;
  final bool split;

  @override
  State<_RefundGoods> createState() => _RefundGoodsState();
}

class _RefundGoodsState extends State<_RefundGoods> {
  final ids = <String>{};

  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    final rows = widget.option.lines;
    final selected = rows.where((line) => ids.contains(line.item.id)).toList();
    final total = MinorUnits.sum(selected.map((e) => e.amount));
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.refund_goods, style: context.heading.copyWith(fontSize: 21)),
          const SizedBox(height: 8),
          Text(
            '${widget.option.name} · ${MinorUnits.rub(widget.option.available)}',
            style: context.subhead,
          ),
          const SizedBox(height: 6),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: rows.length + 1,
              itemBuilder: (ctx, i) {
                if (i == 0) {
                  return Text(
                    [
                      if (widget.split) s.refund_portions,
                      s.refund_goods_hint,
                    ].join(' '),
                    style: context.caption,
                  );
                }
                final entry = rows[i - 1];
                final item = entry.item;
                return CheckboxListTile(
                  value: ids.contains(item.id),
                  contentPadding: EdgeInsets.zero,
                  title: Text(item.name),
                  subtitle: Text(
                    MinorUnits.rub(entry.amount),
                    style: context.caption,
                  ),
                  onChanged: (v) => setState(() {
                    if (v == true) {
                      ids.add(item.id);
                    } else {
                      ids.remove(item.id);
                    }
                  }),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          FilledButton(
            onPressed: () => Navigator.pop(context, selected),
            child: Text(
              selected.isEmpty
                  ? s.refund_by_amount
                  : s.refund_selection(amount: MinorUnits.rub(total)),
            ),
          ),
        ],
      ),
    );
  }
}
