import 'package:monekin/app/transactions/details/transaction_details.page.dart';
import 'package:monekin/core/database/services/shocknight/ledger_links.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/transaction/transaction_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';

import 'components.dart';
import 'entry_editor.dart';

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
  const PaymentPage(this.db, this.tx, {super.key});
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
});

class _PaymentPageState extends State<PaymentPage> {
  late final ledger = LedgerService(widget.db);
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
    );
  }

  void refresh() {
    if (mounted) {
      setState(() {
        details = _load();
      });
    }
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
    final prior = (await widget.db.firstRow(
      '''
      SELECT COALESCE(SUM(t.valueMinor),0) AS v
      FROM transactions t JOIN sf_ledger l ON l.tx=t.id WHERE l.refund_of=?
    ''',
      [widget.tx],
    ))!.read<int>('v');
    if (!mounted) return;
    if (prior >= d.totalMinor) {
      inform(context, t.sf.refund_max);
      return;
    }
    await enterPayment(
      context,
      widget.db,
      draft: FinanceDraft(
        merchant: d.merchant,
        totalMinor: d.totalMinor - prior,
        date: DateTime.now(),
        accountId: d.accountId,
        source: DraftSource.manual,
        kind: FlowKind.refund,
        refundOf: widget.tx,
        categoryId: d.categoryId,
        oneOff: d.oneOff,
      ),
    );
    refresh();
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
            if (!split && d.kind == FlowKind.expense) ...[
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
