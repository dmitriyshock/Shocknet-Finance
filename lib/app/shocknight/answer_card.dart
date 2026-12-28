import 'package:flutter/services.dart';
import 'package:monekin/core/database/services/shocknight/assistant_tools.dart';
import 'package:monekin/core/database/services/shocknight/chat_service.dart';
import 'package:share_plus/share_plus.dart';

import 'components.dart';
import 'payment_page.dart';

String answerText(ToolAnswer result, String prompt) {
  final i = result.intent;
  final period = periodLabel(i.window);
  final lines = <String>[];
  void amount(String title, int? n) {
    if (n != null) lines.add('$title  ·  ${MinorUnits.rub(n)}');
  }

  if (i.name == 'create_transaction') {
    return [
      if (result.drafts.isEmpty) t.sf.needs_explicit else t.sf.drafts_ready,
      if (result.partial) t.sf.speech_partial,
      for (final d in result.drafts)
        '${d.merchant}  ·  ${MinorUnits.rub(d.totalMinor)}',
    ].join('\n');
  }
  final heading = switch (i.name) {
    'get_budgets' => t.sf.budget,
    'get_recurring_expenses' => t.sf.recurring,
    'get_receipts' => t.sf.receipts,
    'get_receipt_items' => t.sf.items,
    'get_categories' => t.sf.categories,
    'get_product_statistics' => t.sf.frequent,
    'generate_report' => t.sf.report,
    'search_transactions' || 'get_transactions' => t.sf.transactions,
    'delete_transaction' => t.sf.remove,
    'update_transaction' => t.sf.edit,
    'categorize_transaction' => t.sf.category,
    _ => t.sf.overview,
  };
  final query = [
    if (i.product.isNotEmpty)
      result.rows.length == 1 &&
              const [
                'get_receipt_items',
                'get_product_statistics',
              ].contains(i.name)
          ? result.rows.single.title
          : '«${i.product}…»',
    if (i.query.isNotEmpty) '«${i.query}»',
    if (i.category.isNotEmpty) i.category,
  ].join(' · ');
  lines.add(
    [
      if (query.isEmpty) heading else query,
      period,
      if (i.skipOneOff) t.sf.exclude_large,
      if (i.subscriptionsOnly) t.sf.subscriptions,
    ].join(' · '),
  );
  if (result.change) {
    lines.add(result.rows.isEmpty ? t.sf.no_results : t.sf.choose_operation);
    return lines.join('\n\n');
  }
  if (result.previousExpense != null) {
    amount(t.sf.expenses, result.expense);
    amount(t.sf.income, result.income);
    lines.add('\n${periodLabel(i.previous ?? i.window.shift(-1))}');
    amount(t.sf.expenses, result.previousExpense);
    amount(t.sf.income, result.previousIncome);
    lines.add('');
    amount(
      '${t.sf.difference} · ${t.sf.expenses}',
      result.expense! - result.previousExpense!,
    );
    if (result.income != null && result.previousIncome != null) {
      amount(
        '${t.sf.difference} · ${t.sf.income}',
        result.income! - result.previousIncome!,
      );
    }
    return lines.join('\n');
  }
  if (result.rows.isEmpty &&
      const ['get_receipt_items', 'get_product_statistics'].contains(i.name)) {
    return '${lines.first}\n\n${t.sf.no_stats}';
  }
  if (i.name == 'get_recurring_expenses') lines.add(t.sf.regular_note);
  if (result.rows.isEmpty &&
      (result.income ?? 0) == 0 &&
      (result.expense ?? 0) == 0) {
    lines.add(t.sf.no_results);
  } else {
    amount(t.sf.expenses, result.expense);
    if ((result.income ?? 0) != 0 || i.name == 'generate_report') {
      amount(t.sf.income, result.income);
    }
    if (result.purchases != null && result.purchases! > 0) {
      lines.add('${t.sf.purchases}  ·  ${result.purchases}');
    }
    if (result.average != null && result.purchases! > 1) {
      amount(t.sf.average, result.average);
    }
  }
  if (RegExp('баланс|остат|остал', caseSensitive: false).hasMatch(prompt)) {
    amount(t.sf.balance, result.balance);
  }
  if (result.categorized &&
      result.rows.isNotEmpty &&
      (result.rows.first.minor ?? 0) > 0 &&
      RegExp('сократ|эконом|уменьш', caseSensitive: false).hasMatch(prompt)) {
    final top = result.rows.first;
    lines.add(
      '\n${t.sf.biggest(name: top.title)} ${t.sf.save_tenth(value: MinorUnits.rub(MinorUnits.ratio(top.minor!, 1, 10)))}',
    );
  }
  return lines.join('\n');
}

String rowDetail(AnswerRow row) {
  final text = switch (row.detail) {
    'week' => t.sf.week,
    'month' => t.sf.month,
    'day' => t.sf.day,
    'year' => t.sf.year,
    final String v => v.split('-').reversed.join('.'),
    _ => '',
  };
  return [
    if (text.isNotEmpty) text,
    if (row.count != null) '× ${row.count}',
  ].join(' · ');
}

String answerForSharing(SfMessage msg) {
  final rows = decodeRows(msg.data);
  return [
    msg.content,
    if (rows.isNotEmpty) '',
    for (final r in rows)
      [
        r.title,
        if (rowDetail(r).isNotEmpty) rowDetail(r),
        if (r.minor != null) MinorUnits.rub(r.minor!),
      ].join('  ·  '),
  ].join('\n');
}

class AnswerCard extends StatelessWidget {
  const AnswerCard(
    this.db,
    this.message, {
    super.key,
    this.retry,
    this.explain,
    this.review,
    this.provider,
  });
  final AppDB db;
  final SfMessage message;
  final VoidCallback? retry, explain, review;
  final String? provider;
  Future<void> share(BuildContext context, {bool copy = false}) async {
    try {
      final text = answerForSharing(message);
      if (copy) {
        await Clipboard.setData(ClipboardData(text: text));
        if (context.mounted) inform(context, t.sf.copied);
      } else {
        await SharePlus.instance.share(ShareParams(text: text));
      }
    } catch (_) {
      if (context.mounted) inform(context, t.sf.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = message.role == 'user';
    final rows = decodeRows(message.data);
    final peak = rows.fold<int>(
      0,
      (n, e) => (e.minor ?? 0).abs() > n ? e.minor!.abs() : n,
    );
    Widget tableRow(BuildContext ctx, AnswerRow e) {
      final detail = rowDetail(e);
      return InkWell(
        onTap: e.tx == null ? null : () => showPayment(db, e.tx!),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 4,
                children: [
                  Text(
                    e.title,
                    style: ctx.subhead.copyWith(fontSize: 14.5),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (e.minor != null)
                    Text(
                      MinorUnits.rub(e.minor!),
                      style: ctx.subhead.copyWith(fontSize: 14.5),
                    ),
                ],
              ),
              if (detail.isNotEmpty) Text(detail, style: ctx.caption),
              if (peak > 0 && e.minor != null) ...[
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: e.minor!.abs() / peak,
                  minHeight: 5,
                  borderRadius: BorderRadius.circular(9),
                  backgroundColor: ctx.tones.surfaceContainerHigh,
                  color: ctx.night ? Palette.mint : ctx.tones.primary,
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.only(
        bottom: 13,
        left: user ? 32 : 0,
        right: user ? 0 : 6,
      ),
      child: Align(
        alignment: user ? Alignment.centerRight : Alignment.centerLeft,
        child: Panel(
          padding: EdgeInsets.fromLTRB(15, 13, 15, user ? 13 : 7),
          color: user ? context.tones.primaryContainer : context.panelColor,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (provider != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(provider!, style: context.caption),
                ),
              SelectableText(
                message.content,
                style: TextStyle(
                  height: 1.42,
                  fontSize: 15.5,
                  color: user
                      ? context.tones.onPrimaryContainer
                      : context.tones.onSurface,
                ),
              ),
              if (rows.isNotEmpty) ...[
                const SizedBox(height: 12),
                for (final row in rows.take(5)) tableRow(context, row),
                if (rows.length > 5)
                  TextButton(
                    onPressed: () => sheet<void>(
                      context,
                      (ctx) => ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                        itemCount: rows.length,
                        itemBuilder: (ctx, index) => tableRow(ctx, rows[index]),
                      ),
                    ),
                    child: Text(t.sf.more_rows(n: rows.length)),
                  ),
              ],
              if (review != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: FilledButton.tonal(
                    onPressed: review,
                    child: Text(t.sf.review),
                  ),
                ),
              if (explain != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextButton.icon(
                    onPressed: explain,
                    icon: const Icon(Icons.auto_awesome_outlined),
                    label: Text(t.sf.ai_explain),
                  ),
                ),
              if (!user)
                Wrap(
                  children: [
                    IconButton(
                      tooltip: t.sf.copy,
                      onPressed: () => share(context, copy: true),
                      icon: const Icon(Icons.copy_rounded, size: 19),
                    ),
                    IconButton(
                      tooltip: t.sf.share,
                      onPressed: () => share(context),
                      icon: const Icon(Icons.ios_share_rounded, size: 19),
                    ),
                    if (retry != null)
                      IconButton(
                        tooltip: t.sf.retry_chat,
                        onPressed: retry,
                        icon: const Icon(Icons.replay_rounded, size: 20),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
