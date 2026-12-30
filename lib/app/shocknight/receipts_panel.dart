import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/gmail_sync.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/shocknight/receipt_inbox.dart';

import 'cloud_ui.dart';
import 'components.dart';
import 'entry_editor.dart';
import 'gmail_page.dart';
import 'payment_page.dart';
import 'receipt_flow.dart';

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
  InboxTab tab = InboxTab.receipts;
  final search = TextEditingController();
  String query = '';
  bool searching = false, loadingMore = false;
  Timer? debounce;
  late Future<InboxPage> inbox = load();
  late final ledger = LedgerService(widget.db);

  Future<InboxPage> load({InboxCursor? after}) =>
      ReceiptInbox(widget.db).page(tab: tab, query: query, after: after);

  @override
  void dispose() {
    debounce?.cancel();
    search.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ReceiptsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) refresh();
  }

  void refresh() {
    loadingMore = false;
    inbox = load();
  }

  void reload() {
    if (mounted) setState(refresh);
  }

  void filter(String value) {
    debounce?.cancel();
    void apply() {
      if (!mounted || query == value.trim()) return;
      setState(() {
        query = value.trim();
        refresh();
      });
    }

    if (value.isEmpty) {
      apply();
    } else {
      debounce = Timer(const Duration(milliseconds: 260), apply);
    }
  }

  void selectTab(InboxTab value) {
    if (value == tab) return;
    debounce?.cancel();
    FocusScope.of(context).unfocus();
    setState(() {
      tab = value;
      search.clear();
      searching = false;
      query = '';
      refresh();
    });
  }

  Future<void> more(InboxPage previous) async {
    if (loadingMore || previous.next == null) return;
    final request = inbox;
    setState(() => loadingMore = true);
    try {
      final extra = await load(after: previous.next);
      if (!mounted || request != inbox) return;
      final combined = (
        receipts: [...previous.receipts, ...extra.receipts],
        events: [...previous.events, ...extra.events],
        pending: extra.pending,
        next: extra.next,
      );
      setState(() {
        loadingMore = false;
        inbox = SynchronousFuture(combined);
      });
    } catch (_) {
      if (!mounted || request != inbox) return;
      setState(() => loadingMore = false);
      inform(context, t.sf.error);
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
      'multiple_receipts' => t.sf.multiple_receipts,
      'unrecognized' => t.sf.unrecognized,
      _ => t.sf.uncertain,
    },
  };
  Widget receiptTile(ReceiptSummary item) {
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
                    Expanded(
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
            '${dateLabel(DateTime.parse(item.created).toLocal(), time: true)} · ${sourceTitle(item.source)}\n${status(item)}',
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: inbox,
    builder: (ctx, snapshot) {
      final view = snapshot.connectionState == ConnectionState.done
          ? snapshot.data
          : null;
      final pending = snapshot.data?.pending ?? 0;
      final receipt = tab == InboxTab.receipts;
      final review = tab == InboxTab.review;
      final count = receipt
          ? (view?.receipts.length ?? 0)
          : (view?.events.length ?? 0);
      final compact =
          MediaQuery.sizeOf(context).width < 355 ||
          MediaQuery.textScalerOf(context).scale(16) > 20;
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
            child: searching
                ? TextField(
                    autofocus: true,
                    controller: search,
                    maxLength: 100,
                    textInputAction: TextInputAction.search,
                    onChanged: filter,
                    onSubmitted: (value) {
                      debounce?.cancel();
                      setState(() {
                        query = value.trim();
                        refresh();
                      });
                    },
                    decoration: InputDecoration(
                      counterText: '',
                      hintText: receipt ? t.sf.inbox_hint : t.sf.inbox_subject,
                      hintStyle: ctx.caption,
                      prefixIcon: const Icon(Icons.search_rounded),
                      filled: true,
                      fillColor: ctx.panelColor,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(18),
                        borderSide: BorderSide.none,
                      ),
                      suffixIcon: IconButton(
                        onPressed: () {
                          debounce?.cancel();
                          search.clear();
                          setState(() {
                            searching = false;
                            if (query.isNotEmpty) {
                              query = '';
                              refresh();
                            }
                          });
                        },
                        tooltip: t.sf.cancel,
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ),
                  )
                : Row(
                    children: [
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(t.sf.receipts, style: ctx.heading),
                        ),
                      ),
                      IconButton(
                        tooltip: receipt ? t.sf.inbox_find : t.sf.inbox_subject,
                        icon: const Icon(Icons.search_rounded),
                        onPressed: () => setState(() => searching = true),
                      ),
                      IconButton(
                        tooltip: t.sf.gmail_import,
                        icon: const Icon(Icons.mark_email_read_outlined),
                        onPressed: widget.onGmail,
                      ),
                      const SizedBox(width: 4),
                      if (compact)
                        IconButton.filled(
                          tooltip: t.sf.add,
                          onPressed: widget.onReceipt,
                          icon: const Icon(Icons.add_rounded),
                        )
                      else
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
                      selected: tab.index == i,
                      showCheckmark: false,
                      onSelected: (_) => selectTab(InboxTab.values[i]),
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
          else if (count == 0 && query.isNotEmpty)
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  child: EmptyNotice(
                    Icons.search_off_rounded,
                    t.sf.inbox_none,
                    t.sf.inbox_again,
                    action: TextButton(
                      onPressed: () {
                        search.clear();
                        filter('');
                      },
                      child: Text(t.sf.reset),
                    ),
                  ),
                ),
              ),
            )
          else if (count == 0)
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  child: EmptyNotice(
                    receipt
                        ? Icons.receipt_long_outlined
                        : review
                        ? Icons.task_alt_rounded
                        : Icons.history_rounded,
                    receipt
                        ? t.sf.empty_receipts
                        : review
                        ? t.sf.checked
                        : t.sf.no_history,
                    receipt
                        ? t.sf.start_receipts
                        : review
                        ? t.sf.review_hint
                        : t.sf.history_hint,
                    action: receipt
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
                key: ValueKey((tab, query)),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                itemCount: count + (view.next == null ? 0 : 1),
                separatorBuilder: (ctx, i) => const SizedBox(height: 9),
                itemBuilder: (ctx, i) {
                  if (i == count) {
                    return Center(
                      child: loadingMore
                          ? const CircularProgressIndicator()
                          : TextButton.icon(
                              onPressed:
                                  snapshot.connectionState ==
                                      ConnectionState.done
                                  ? () => more(view)
                                  : null,
                              icon: const Icon(Icons.expand_more_rounded),
                              label: Text(t.sf.inbox_more),
                            ),
                    );
                  }
                  return receipt
                      ? receiptTile(view.receipts[i])
                      : eventTile(view.events[i]);
                },
              ),
            ),
        ],
      );
    },
  );
}
