import 'dart:async';

import 'package:monekin/core/database/services/shocknight/refund_links.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';

import 'components.dart';
import 'entry_editor.dart';

/// The owner chooses a payment. Nothing is written by search or preview.
class RefundLinkPage extends StatefulWidget {
  const RefundLinkPage(this.db, this.refund, {super.key});
  final AppDB db;
  final RefundPosting refund;
  @override
  State<RefundLinkPage> createState() => _RefundLinkPageState();
}

class _RefundLinkPageState extends State<RefundLinkPage> {
  late final links = RefundLinks(widget.db);
  final pages = ScrollController();
  final field = TextEditingController();
  final matches = <RefundPosting>[];
  int generation = 0;
  bool more = false, busy = false, confirming = false;
  String? error;
  Timer? debounce;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    debounce?.cancel();
    pages.dispose();
    field.dispose();
    super.dispose();
  }

  void _search(String value) {
    debounce?.cancel();
    generation++;
    if (pages.hasClients) pages.jumpTo(0);
    setState(() {
      more = false;
      busy = true;
      error = null;
      matches.clear();
    });
    debounce = Timer(const Duration(milliseconds: 250), _load);
  }

  Future<void> _load() async {
    final request = ++generation;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await links.purchases(
        widget.refund,
        query: field.text,
        after: matches.lastOrNull,
      );
      if (!mounted || request != generation) return;
      matches.addAll(result.rows);
      more = result.more;
    } catch (e) {
      if (mounted && request == generation) error = reasonFor(e);
    } finally {
      if (mounted && request == generation) setState(() => busy = false);
    }
  }

  Future<void> _connect(RefundPosting sale) async {
    if (confirming) return;
    FocusScope.of(context).unfocus();
    final refund = widget.refund;
    final s = t.sf;
    String describe(String label, RefundPosting item) => [
      label,
      item.title,
      if (!PrivateModeService.instance.hidden)
        MinorUnits.rub(item.signedMinor.abs()),
      dateLabel(item.date, year: true),
      item.account,
    ].join(' · ');
    setState(() => confirming = true);
    try {
      final confirmed = await confirmAction(
        context,
        s.link_refund,
        [
          describe(s.refund, refund),
          describe(s.pick_purchase, sale),
          if (sale.inn != null && refund.inn != null && refund.inn != sale.inn)
            s.different_seller,
          s.refund_link_confirm,
        ].join('\n\n'),
        action: s.link_refund,
      );
      if (!confirmed || !mounted) return;
      await links.connect(refund, sale);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        inform(context, reasonFor(e));
        _search(field.text);
      }
    } finally {
      if (mounted) setState(() => confirming = false);
    }
  }

  Widget _row(RefundPosting sale) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Panel(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      onTap: confirming ? null : () => _connect(sale),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  sale.title,
                  style: context.subhead,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              const Icon(Icons.chevron_right_rounded),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${dateLabel(sale.date, time: true)} · ${sale.account}',
            style: context.caption,
          ),
          const SizedBox(height: 8),
          Amount(
            -sale.signedMinor,
            style: context.heading.copyWith(fontSize: 20),
          ),
          if (sale.available != -sale.signedMinor) ...[
            const SizedBox(height: 6),
            Text(t.sf.refund_for, style: context.caption),
            Amount(sale.available, style: context.subhead),
          ],
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    return PageFrame(
      s.pick_purchase,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: TextField(
              controller: field,
              enabled: !confirming,
              onChanged: _search,
              maxLength: 150,
              enableIMEPersonalizedLearning: false,
              decoration: fieldDecoration(context, s.refund_search).copyWith(
                counterText: '',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: field.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: s.cancel,
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () {
                          field.clear();
                          _search('');
                        },
                      ),
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: pages,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemCount: matches.length + 2,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(2, 0, 2, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.refund.title,
                          style: context.subhead,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '${dateLabel(widget.refund.date, time: true)} · ${widget.refund.account}',
                          style: context.caption,
                        ),
                        const SizedBox(height: 4),
                        Amount(
                          widget.refund.signedMinor,
                          prefix: '+',
                          style: context.heading.copyWith(
                            fontSize: 24,
                            color: context.tones.primary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(s.link_refund_hint, style: context.caption),
                      ],
                    ),
                  );
                }
                if (index <= matches.length) return _row(matches[index - 1]);
                if (busy) return const LinearProgressIndicator();
                if (error != null) {
                  return EmptyNotice(
                    Icons.error_outline_rounded,
                    s.error,
                    error!,
                    action: TextButton(onPressed: _load, child: Text(s.retry)),
                  );
                }
                if (matches.isEmpty) {
                  return EmptyNotice(
                    Icons.receipt_long_outlined,
                    s.nothing_found,
                    field.text.isEmpty ? s.refund_no_sales : s.empty_search,
                  );
                }
                if (more) {
                  return TextButton(
                    onPressed: _load,
                    child: Text(s.refund_more),
                  );
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        ],
      ),
    );
  }
}
