import 'dart:convert';

import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/gmail_sync.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';

import 'cloud_ui.dart';
import 'components.dart';
import 'entry_editor.dart';
import 'gmail_page.dart';
import 'payment_page.dart';
import 'receipt_flow.dart';

typedef _Receipt = ({
  String tx,
  String name,
  String source,
  DateTime date,
  int total,
  int count,
  bool refund,
});
typedef _Inbox = ({
  List<_Receipt> receipts,
  List<SfImport> history,
  List<SfImport> pending,
});

class ReceiptsPanel extends StatefulWidget {
  const ReceiptsPanel(
    this.db,
    this.revision, {
    super.key,
    required this.onReceipt,
    required this.onGmail,
  });
  final AppDB db;
  final int revision;
  final VoidCallback onReceipt, onGmail;
  @override
  State<ReceiptsPanel> createState() => _ReceiptsPanelState();
}

class _ReceiptsPanelState extends State<ReceiptsPanel> {
  int tab = 0;
  late Future<_Inbox> inbox = load();
  late final ledger = LedgerService(widget.db);
  Future<_Inbox> load() async {
    final rows = await widget.db.rows('''
      SELECT r.merchant,r.purchased,r.total_minor,r.refund,r.source,
        (SELECT COUNT(*) FROM sf_items i WHERE i.receipt_id=r.id) AS amount,
        MIN(l.tx) AS tx
      FROM sf_receipts r JOIN sf_ledger l ON l.receipt_id=r.id
      GROUP BY r.id ORDER BY r.purchased DESC,r.id
    ''');
    final docs = <_Receipt>[
      for (final r in rows)
        (
          tx: r.read<String>('tx'),
          name: r.read<String>('merchant'),
          source: r.read<String>('source'),
          date: DateTime.parse(r.read<String>('purchased')),
          total: r.read<int>('total_minor'),
          count: r.read<int>('amount'),
          refund: r.read<int>('refund') == 1,
        ),
    ];
    // Load only metadata here. A stored draft is retrieved after the user
    // selects one specific entry for review.
    final list = await widget.db.rows('''
      SELECT id,source,account_key,message_id,created,subject,reason,state,
         NULL AS payload,tx,candidate,batch_id FROM sf_imports ORDER BY created DESC,id
    ''');
    final history = [
      for (final item in list) widget.db.sfImports.map(item.data),
    ];
    return (
      receipts: docs,
      history: history,
      pending: history
          .where((i) => i.state == 'review' || i.state == 'failed')
          .toList(),
    );
  }

  @override
  void didUpdateWidget(ReceiptsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) inbox = load();
  }

  void reload() {
    if (mounted) {
      setState(() {
        inbox = load();
      });
    }
  }

  Future<void> inspect(SfImport item) async {
    final pending = item.state == 'review' || item.state == 'failed';
    final tx = item.tx ?? item.candidate;
    final canUndo =
        item.source == 'bank' && item.batchId != null && item.state != 'undone';
    if (tx != null && !pending && !canUndo) {
      await showPayment(widget.db, tx);
      return;
    }
    final options = {
      if (pending &&
          item.accountKey != null &&
          item.messageId != null &&
          item.reason == 'ofd_link')
        6: t.sf.ofd_open,
      if (pending) 1: t.sf.to_check,
      if (tx != null) 2: t.sf.open_payment,
      if (pending && item.accountKey != null && item.messageId != null)
        3: t.sf.mail_review,
      if (pending) 4: t.sf.ignore,
      if (canUndo) 5: t.sf.undo_import,
    };
    if (options.isEmpty) return;
    final choice = await choose<int>(
      context,
      item.subject.isEmpty ? t.sf.actions : item.subject,
      options,
    );
    if (!mounted || choice == null) return;
    try {
      switch (choice) {
        case 6:
          final service = GmailSync(CloudLinks(widget.db));
          try {
            final result = await whileBusy(
              context,
              t.sf.checking,
              () => service.receiptLinks(item.id),
            );
            if (!mounted) return;
            await importOfdLink(
              context,
              widget.db,
              result.links,
              source: DraftSource.gmail,
              accountId: result.account,
              received: result.received,
              reviewId: item.id,
            );
          } catch (e) {
            if (mounted) cloudError(context, e);
          } finally {
            service.close();
          }
        case 1:
          final db = widget.db;
          final value = await (db.select(
            db.sfImports,
          )..where((t) => t.id.equals(item.id))).getSingle();
          final d = value.payload == null
              ? FinanceDraft(
                  merchant: '',
                  totalMinor: 0,
                  date: DateTime.parse(value.created).toLocal(),
                  source: value.source == 'gmail'
                      ? DraftSource.gmail
                      : DraftSource.manual,
                  receipt: true,
                  needsReview: true,
                )
              : FinanceDraft.fromJson(jsonDecode(value.payload!));
          if (!mounted) return;
          await enterPayment(context, db, draft: d, reviewId: item.id);
        case 2:
          await showPayment(widget.db, tx!);
        case 3:
          final service = GmailSync(CloudLinks(widget.db));
          try {
            final result = await whileBusy(
              context,
              t.sf.checking,
              () => service.refresh(
                item.accountKey!,
                interactive: true,
                retryId: item.id,
              ),
            );
            if (mounted) inform(context, mailResult(result));
          } catch (e) {
            if (mounted) cloudError(context, e);
          } finally {
            service.close();
          }
        case 4:
          if (await confirmAction(
            context,
            t.sf.ignore,
            t.sf.ignore_info,
            action: t.sf.ignore,
          )) {
            await ledger.dismiss(item.id);
          }
        case 5:
          if (await confirmAction(
            context,
            t.sf.undo_import,
            t.sf.undo_hint,
            action: t.sf.undo_import,
            danger: true,
          )) {
            await ledger.undoStatement(item.batchId!);
            if (mounted) inform(context, t.sf.undone);
          }
      }
      reload();
    } catch (e) {
      if (mounted) {
        inform(
          context,
          e is FormatException && e.message == 'batch_changed'
              ? t.sf.changed
              : reasonFor(e),
        );
      }
    }
  }

  String status(SfImport item) => switch (item.state) {
    'imported' => item.reason == 'linked' ? t.sf.linked : t.sf.imported,
    'duplicate' => t.sf.duplicate_short,
    'ignored' => t.sf.ignored,
    'undone' => t.sf.undone,
    'failed' => t.sf.pending_error,
    _ => switch (item.reason) {
      'similar' || 'multiple' => t.sf.similar,
      'conflicting_ids' || 'different_amount' => t.sf.conflict,
      'too_large' => t.sf.too_large,
      'amount' => t.sf.check_total,
      'account' => t.sf.select_account,
      'ofd_link' => t.sf.ofd_found,
      'unrecognized' => t.sf.unrecognized,
      _ => t.sf.uncertain,
    },
  };
  Widget receiptTile(_Receipt item) {
    final subtitle = [
      dateLabel(item.date),
      sourceTitle(item.source),
      if (item.count == 0) t.sf.no_lines else t.sf.item_count(n: item.count),
    ];
    return Panel(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
      onTap: () => showPayment(widget.db, item.tx),
      child: Row(
        children: [
          IconBubble(
            item.refund ? Icons.undo_rounded : Icons.receipt_long_outlined,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.name,
                        style: context.subhead,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Amount(
                        item.total,
                        prefix: item.refund ? '+' : '',
                        align: Alignment.centerRight,
                        style: context.subhead.copyWith(
                          color: item.refund ? context.positive : null,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(subtitle.join(' · '), style: context.caption),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget eventTile(SfImport item) {
    final pending = item.state == 'review' || item.state == 'failed';
    final canOpen =
        pending ||
        item.tx != null ||
        item.candidate != null ||
        (item.source == 'bank' && item.state != 'undone');
    return Panel(
      padding: EdgeInsets.zero,
      child: SettingRow(
        pending
            ? Icons.rule_rounded
            : item.state == 'imported'
            ? Icons.check_rounded
            : Icons.history_rounded,
        item.subject.isEmpty ? sourceTitle(item.source) : item.subject,
        canOpen ? () => inspect(item) : null,
        detail:
            '${dateLabel(DateTime.parse(item.created), time: true)} · ${sourceTitle(item.source)}\n${status(item)}',
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: inbox,
    builder: (ctx, snapshot) {
      final view = snapshot.data;
      final pending = view?.pending.length ?? 0;
      final count = tab == 0
          ? (view?.receipts.length ?? 0)
          : tab == 1
          ? pending
          : (view?.history.length ?? 0);
      final titles = [
        t.sf.all,
        t.sf.review + (pending > 0 ? ' · $pending' : ''),
        t.sf.history,
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(17, 6, 12, 8),
            child: Row(
              children: [
                Expanded(child: Text(t.sf.receipts, style: ctx.heading)),
                IconButton(
                  tooltip: t.sf.gmail_import,
                  icon: const Icon(Icons.mark_email_read_outlined),
                  onPressed: widget.onGmail,
                ),
                const SizedBox(width: 4),
                FilledButton.icon(
                  onPressed: widget.onReceipt,
                  icon: const Icon(Icons.add_rounded, size: 19),
                  label: Text(t.sf.add),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                for (final (i, label) in titles.indexed)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(label),
                      selected: tab == i,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => tab = i),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (snapshot.hasError)
            Expanded(
              child: Center(
                child: TextButton(onPressed: reload, child: Text(t.sf.retry)),
              ),
            )
          else if (view == null)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (count == 0)
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  child: EmptyNotice(
                    tab == 0
                        ? Icons.receipt_long_outlined
                        : tab == 1
                        ? Icons.task_alt_rounded
                        : Icons.history_rounded,
                    tab == 0
                        ? t.sf.empty_receipts
                        : tab == 1
                        ? t.sf.checked
                        : t.sf.no_history,
                    tab == 0
                        ? t.sf.start_receipts
                        : tab == 1
                        ? t.sf.review_hint
                        : t.sf.history_hint,
                    action: tab == 0
                        ? Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 10,
                            runSpacing: 6,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: widget.onReceipt,
                                icon: const Icon(
                                  Icons.qr_code_scanner_rounded,
                                  size: 18,
                                ),
                                label: Text(t.sf.import_receipt),
                              ),
                              TextButton(
                                onPressed: widget.onGmail,
                                child: Text(t.sf.connect_gmail),
                              ),
                            ],
                          )
                        : null,
                  ),
                ),
              ),
            )
          else
            Expanded(
              child: ListView.separated(
                key: PageStorageKey('receipts-$tab'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                itemCount: count,
                separatorBuilder: (ctx, i) => const SizedBox(height: 9),
                itemBuilder: (ctx, i) => tab == 0
                    ? receiptTile(view.receipts[i])
                    : eventTile(tab == 1 ? view.pending[i] : view.history[i]),
              ),
            ),
        ],
      );
    },
  );
}
