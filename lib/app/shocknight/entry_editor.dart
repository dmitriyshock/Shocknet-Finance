import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:monekin/app/accounts/all_accounts_page.dart';
import 'package:monekin/app/categories/categories_list_page.dart';
import 'package:monekin/core/database/services/shocknight/category_matcher.dart';
import 'package:monekin/core/database/services/shocknight/deduplication.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';

import 'components.dart';
import 'suggestion_sheet.dart';

part 'receipt_fields.dart';
part 'split_editor.dart';

Future<FinanceDraft?> editDraft(
  BuildContext context,
  AppDB db, {
  FinanceDraft? draft,
  bool existing = false,
  bool receipt = false,
  int? refundLimit,
}) => sheet<FinanceDraft>(
  context,
  (ctx) => EntryEditor(
    db,
    draft: draft,
    existing: existing,
    receipt: receipt,
    refundLimit: refundLimit,
  ),
);

Future<bool> _confirmAmounts(BuildContext context, FinanceDraft draft) =>
    confirmAction(
      context,
      t.sf.review,
      [
        if (draft.ambiguousTotal)
          t.sf.difference_warning(
            amount: MinorUnits.rub(draft.discrepancy.abs()),
          ),
        if (draft.inconsistentItems) t.sf.line_conflict,
      ].join('\n\n'),
    );

Future<ImportResult?> approveDraft(
  BuildContext context,
  AppDB db,
  FinanceDraft draft, {
  String? reviewId,
}) async {
  final ledger = LedgerService(db);
  var action = ImportAction.automatic;
  String? target;
  draft.validate(confirmed: true);
  if (draft.requiresAmountCheck) {
    final ok = await _confirmAmounts(context, draft);
    if (!ok || !context.mounted) return null;
  }
  final check = await ledger.dedup.check(
    draft,
    draft.accountId ?? await ledger.defaultAccount(),
  );
  if (!context.mounted) return null;
  if (check.type == MatchType.possible || check.type == MatchType.attach) {
    final prior = await ledger.draftFor(check.tx!);
    if (!context.mounted) return null;
    final resolution = await sheet<ImportAction>(
      context,
      (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.sf.similar, style: ctx.heading),
            const SizedBox(height: 8),
            Text(t.sf.match_hint, style: ctx.caption),
            const SizedBox(height: 14),
            for (final e in [prior, draft])
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: IconBubble(
                  e == prior ? Icons.history_rounded : Icons.add_rounded,
                ),
                title: Text(e.merchant),
                subtitle: Text(
                  '${dateLabel(e.date, time: true)} · ${sourceTitle(e.source.name)}',
                ),
                trailing: Text(
                  MinorUnits.rub(e.totalMinor),
                  style: ctx.subhead,
                ),
              ),
            const SizedBox(height: 14),
            if (prior.payments.isEmpty && draft.payments.isEmpty)
              FilledButton(
                onPressed: () => Navigator.pop(ctx, ImportAction.link),
                child: Text(t.sf.link),
              ),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, ImportAction.separate),
              child: Text(t.sf.separate),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t.sf.cancel),
            ),
          ],
        ),
      ),
    );
    if (resolution == null) return null;
    action = resolution;
    if (action == ImportAction.link) target = check.tx;
  }
  final result = await ledger.save(
    draft,
    confirmed: true,
    action: action,
    linkTo: target,
    reviewId: reviewId,
  );
  if (context.mounted) {
    inform(context, switch (result.state) {
      ImportState.linked => t.sf.linked,
      ImportState.duplicate => t.sf.duplicate,
      ImportState.review =>
        result.reason == 'conflicting_ids' ||
                result.reason == 'different_amount'
            ? t.sf.conflict
            : t.sf.needs_review,
      _ => t.sf.saved,
    });
  }
  return result;
}

Future<bool> enterPayment(
  BuildContext context,
  AppDB db, {
  FinanceDraft? draft,
  String? tx,
  String? reviewId,
  bool receipt = false,
  int? refundLimit,
}) async {
  try {
    final initial = tx == null ? draft : await LedgerService(db).draftFor(tx);
    if (!context.mounted) return false;
    final value = await editDraft(
      context,
      db,
      draft: initial,
      existing: tx != null,
      receipt: receipt,
      refundLimit: refundLimit,
    );
    if (value == null || !context.mounted) return false;
    if (tx != null) {
      if (value.requiresAmountCheck && !await _confirmAmounts(context, value)) {
        return false;
      }
      await LedgerService(db).updatePayment(tx, value, expected: initial);
      if (context.mounted) inform(context, t.sf.saved);
      return true;
    }
    return await approveDraft(context, db, value, reviewId: reviewId) != null;
  } catch (e) {
    if (context.mounted) inform(context, reasonFor(e));
    return false;
  }
}

InputDecoration fieldDecoration(
  BuildContext context,
  String label, {
  String? suffix,
  IconData? icon,
}) => InputDecoration(
  labelText: label,
  suffixText: suffix,
  prefixIcon: icon == null ? null : Icon(icon, size: 20),
  filled: true,
  fillColor: context.tones.surfaceContainerHigh.withValues(alpha: .58),
  border: OutlineInputBorder(
    borderRadius: BorderRadius.circular(16),
    borderSide: BorderSide.none,
  ),
  enabledBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(16),
    borderSide: BorderSide.none,
  ),
);

class NumberBox extends StatelessWidget {
  const NumberBox(
    this.controller,
    this.label, {
    super.key,
    this.focus = false,
    this.big = false,
    this.onChanged,
    this.money = true,
    this.locked = false,
    this.signed = false,
  });
  final TextEditingController controller;
  final String label;
  final bool focus, big, money, locked, signed;
  final ValueChanged<String>? onChanged;
  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    autofocus: focus,
    readOnly: locked,
    onChanged: onChanged,
    keyboardType: TextInputType.numberWithOptions(
      decimal: true,
      signed: signed,
    ),
    textInputAction: TextInputAction.next,
    // Keep an invalid paste visible. Stripping symbols can silently turn
    // "12*20" into a different amount, or a negative number into a debit.
    // The form validates the unmodified value with MinorUnits.parse.
    style: big ? context.heading.copyWith(fontSize: 31) : null,
    decoration: fieldDecoration(context, label, suffix: money ? '₽' : null),
  );
}

String rawAmount(int? minor) => minor == null
    ? ''
    : MinorUnits.decimal(
        minor,
        separator: ',',
      ).replaceFirst(RegExp(r',00$'), '');
String rawQuantity(int? quantity) => quantity == null
    ? ''
    : MinorUnits.decimal(
        quantity,
        separator: ',',
        digits: 6,
      ).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r',$'), '');

Future<String?> categoryPicker(
  BuildContext context,
  Map<String, CategoryInfo> categories,
  String? value, {
  bool income = false,
}) async {
  final allowed = categories.values.where(
    (c) => c.kind == 'B' || c.kind == (income ? 'I' : 'E'),
  );
  return choose<String>(context, t.sf.category, {
    for (final parent in allowed.where((c) => c.parent == null)) ...{
      parent.id: parent.name,
      for (final sub in allowed.where((c) => c.parent == parent.id))
        sub.id: '   ·   ${sub.name}',
    },
  }, selected: value);
}

class EntryEditor extends StatefulWidget {
  const EntryEditor(
    this.db, {
    super.key,
    this.draft,
    this.existing = false,
    this.receipt = false,
    this.refundLimit,
  });
  final AppDB db;
  final FinanceDraft? draft;
  final bool existing, receipt;
  final int? refundLimit;
  @override
  State<EntryEditor> createState() => _EntryEditorState();
}

class _EntryEditorState extends State<EntryEditor> {
  late FinanceDraft current;
  final title = TextEditingController(),
      amount = TextEditingController(),
      note = TextEditingController();
  Map<String, String> accounts = {};
  Map<String, CategoryInfo> cats = {};
  late CategoryMatcher matcher;
  bool loaded = false, manualCategory = false, expanded = false;
  bool get split => current.payments.length > 1;
  String? error;
  bool get transfer => current.kind == FlowKind.transfer;
  bool get expense => current.kind == FlowKind.expense;
  bool get locked =>
      widget.existing &&
      (current.fiscal ||
          current.source == DraftSource.bank ||
          current.refundOf != null);
  @override
  void initState() {
    super.initState();
    current =
        widget.draft ??
        FinanceDraft(
          merchant: '',
          date: DateTime.now(),
          totalMinor: 0,
          source: DraftSource.manual,
          receipt: widget.receipt,
        );
    if (widget.receipt && !current.receipt) {
      current = current.copyWith(receipt: true);
    }
    title.text = current.merchant;
    amount.text = rawAmount(current.totalMinor > 0 ? current.totalMinor : null);
    note.text = current.notes ?? '';
    manualCategory = current.categoryId != null;
    expanded =
        note.text.isNotEmpty ||
        current.oneOff ||
        current.subscription ||
        current.payments.isNotEmpty;
    if (current.payments.isNotEmpty) {
      current = current.copyWith(
        accountId: current.payments.first.accountId,
        payments: split ? current.payments : [],
      );
    }
    _load();
  }

  int request = 0;
  Future<void> _load() async {
    final attempt = ++request;
    try {
      final choices = await LedgerService(widget.db)
          .eligibleAccounts(current.date, transfer: transfer);
      final categories = await AnalyticsService(widget.db).categoryMap();
      final rules = await CategoryMatcher.load(widget.db);
      if (!mounted || request != attempt) return;
      setState(() {
        accounts = choices;
        matcher = rules;
        cats = categories;
        current = current.copyWith(
          accountId:
              current.accountId ??
              accounts.keys
                  .where((id) => id != current.destinationId)
                  .firstOrNull,
          categoryId: current.categoryId ?? matcher.suggest(current),
        );
        loaded = true;
      });
    } catch (_) {
      if (mounted && attempt == request) setState(() => error = t.sf.error);
    }
  }

  @override
  void dispose() {
    for (final c in [title, amount, note]) {
      c.dispose();
    }
    super.dispose();
  }

  void _switch(FlowKind kind) {
    setState(() {
      manualCategory = false;
      current = current.copyWith(
        kind: kind,
        categoryId: null,
        destinationId: null,
        refundOf: null,
        oneOff: false,
        subscription: false,
      );
      current = current.copyWith(
        categoryId: matcher.suggest(current.copyWith(merchant: title.text)),
      );
    });
    _load();
  }

  Future<void> _aiSuggest() async {
    final updated = await suggestCategories(
      context,
      widget.db,
      current.copyWith(merchant: title.text),
    );
    if (updated != null && mounted) {
      setState(() {
        current = updated;
        manualCategory = updated.categoryId != null;
      });
      inform(context, t.sf.item_ai_done);
    }
  }

  Future<void> _receiptFields() async {
    final updated = await sheet<FinanceDraft>(
      context,
      (_) => _ReceiptFields(current, existing: widget.existing),
    );
    if (updated != null && mounted) setState(() => current = updated);
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: current.date,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100, 12, 31),
    );
    if (d == null || !mounted) return;
    setState(
      () => current = current.copyWith(
        date: DateTime(
          d.year,
          d.month,
          d.day,
          current.date.hour,
          current.date.minute,
        ),
      ),
    );
    await _load();
  }

  Future<void> _pickTime() async {
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current.date),
    );
    if (time == null || !mounted) return;
    setState(
      () => current = current.copyWith(
        date: DateTime(
          current.date.year,
          current.date.month,
          current.date.day,
          time.hour,
          time.minute,
        ),
        dateOnly: false,
      ),
    );
  }

  Future<void> _selectAccount({bool destination = false}) async {
    if (split) {
      await _split();
      return;
    }
    final value = await choose<String>(context, t.sf.account, {
      for (final entry in accounts.entries)
        if (!destination || entry.key != current.accountId)
          entry.key: entry.value,
    }, selected: destination ? current.destinationId : current.accountId);
    if (value == null || !mounted) return;
    setState(() {
      if (destination) {
        current = current.copyWith(destinationId: value);
      } else {
        current = current.copyWith(
          accountId: value,
          destinationId: current.destinationId == value
              ? null
              : current.destinationId,
        );
      }
    });
  }

  Future<void> _split() async {
    int total = 0;
    try {
      total = MinorUnits.parse(amount.text);
    } on FormatException {
      total = 0;
    }
    if (total < 2) {
      setState(() => error = t.sf.split_first);
      return;
    }
    final result = await sheet<List<Payment>>(
      context,
      (_) => SplitEditor(
        accounts: accounts,
        total: total,
        first: current.accountId,
        initial: current.payments,
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      error = null;
      current = current.copyWith(
        accountId: result.firstOrNull?.accountId ?? current.accountId,
        payments: result,
      );
    });
  }

  Future<void> _selectCategory() async {
    final id = await categoryPicker(
      context,
      cats,
      current.categoryId,
      income: current.kind == FlowKind.income,
    );
    if (id == null || !mounted) return;
    setState(() {
      manualCategory = true;
      current = current.copyWith(categoryId: id);
    });
  }

  Future<void> _editLine([int? index]) async {
    final result = await sheet<LineItem>(
      context,
      (ctx) => LineEditor(cats, index == null ? null : current.items[index]),
    );
    if (result == null || !mounted) return;
    setState(() {
      final items = current.items.toList();
      if (index == null) {
        items.add(result);
      } else {
        items[index] = result;
      }
      current = current.copyWith(items: items, receipt: true);
    });
  }

  void _submit() {
    try {
      if (!accounts.containsKey(current.accountId) ||
          (transfer && !accounts.containsKey(current.destinationId))) {
        throw const FormatException('account');
      }
      final total = MinorUnits.parse(amount.text);
      final limit = widget.refundLimit;
      if (limit != null && total > limit) {
        setState(
          () => error = t.sf.refund_limit(amount: MinorUnits.rub(limit)),
        );
        return;
      }
      final value = current.copyWith(
        merchant: title.text.trim().isNotEmpty
            ? title.text.trim()
            : transfer
            ? t.sf.transfer
            : cats[current.categoryId]?.name ?? '',
        totalMinor: total,
        notes: note.text.trim().isEmpty ? null : note.text.trim(),
        needsReview: false,
        date: current.date.toLocal(),
      );
      if (value.payments.any((p) => !accounts.containsKey(p.accountId))) {
        throw const FormatException('payments');
      }
      value.validate(confirmed: true);
      Navigator.pop(context, value);
    } catch (e) {
      setState(() => error = reasonFor(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!loaded) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: error == null
            ? const Center(heightFactor: 2, child: CircularProgressIndicator())
            : Text(error!),
      );
    }
    if (accounts.isEmpty) {
      return EmptyNotice(
        Icons.account_balance_wallet_outlined,
        t.sf.accounts,
        t.sf.select_account,
        action: Wrap(
          alignment: WrapAlignment.center,
          children: [
            TextButton(
              onPressed: _pickDate,
              child: Text(dateLabel(current.date, year: true)),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(context);
                RouteUtils.pushRoute(const AllAccountsPage());
              },
              child: Text(t.sf.accounts),
            ),
          ],
        ),
      );
    }
    final category = cats[current.categoryId];
    final types = widget.existing || current.refundOf != null
        ? [current.kind]
        : current.hasReceipt
        ? [FlowKind.expense, FlowKind.refund]
        : FlowKind.values;
    final items = current.items;
    final subtitle = widget.existing
        ? t.sf.edit
        : current.hasReceipt
        ? t.sf.receipt_detail
        : t.sf.new_entry;
    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    subtitle,
                    style: context.heading.copyWith(fontSize: 22),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  tooltip: t.sf.close,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            Flexible(
              child: SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (current.hasReceipt && current.needsReview)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Panel(
                          padding: const EdgeInsets.all(12),
                          onTap: _receiptFields,
                          child: Row(
                            children: [
                              Icon(
                                Icons.fact_check_outlined,
                                color: context.tones.tertiary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  t.sf.review_receipt,
                                  style: context.caption,
                                ),
                              ),
                              const Icon(Icons.chevron_right_rounded, size: 20),
                            ],
                          ),
                        ),
                      ),
                    if (types.length > 1) ...[
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          spacing: 6,
                          children: [
                            for (final kind in types)
                              ChoiceChip(
                                label: Text(flowTitle(kind)),
                                showCheckmark: false,
                                selected: current.kind == kind,
                                onSelected: (_) => _switch(kind),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    NumberBox(
                      amount,
                      t.sf.amount,
                      focus: widget.draft == null,
                      big: true,
                      locked: locked,
                    ),
                    if (widget.refundLimit != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          t.sf.refund_limit(
                            amount: MinorUnits.rub(widget.refundLimit!),
                          ),
                          style: context.caption,
                        ),
                      ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: title,
                      maxLength: 300,
                      buildCounter: (
                        context, {
                        required currentLength,
                        required isFocused,
                        maxLength,
                      }) => null,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: fieldDecoration(
                        context,
                        transfer ? t.sf.description : t.sf.recipient,
                        icon: Icons.storefront_outlined,
                      ),
                      onChanged: (v) {
                        if (!manualCategory && !transfer) {
                          setState(
                            () => current = current.copyWith(
                              categoryId: matcher.suggest(
                                current.copyWith(merchant: v),
                              ),
                            ),
                          );
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    if (!transfer)
                      SettingRow(
                        categoryIcon(current.categoryId),
                        category?.name ?? t.sf.category,
                        _selectCategory,
                        color: category == null
                            ? null
                            : categoryColor(category),
                        trailing: IconButton(
                          tooltip: t.sf.categories,
                          icon: const Icon(Icons.add_circle_outline_rounded),
                          onPressed: () async {
                            await RouteUtils.pushRoute(
                              const CategoriesListPage(),
                            );
                            if (mounted) await _load();
                          },
                        ),
                      ),
                    if (!transfer &&
                        !widget.existing &&
                        (items.isEmpty
                            ? (current.categoryId == null ||
                                      current.categoryId == '18') &&
                                  title.text.trim().isNotEmpty
                            : items.any(
                                (i) =>
                                    i.categoryId == null ||
                                    i.categoryId == '18',
                              )))
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: _aiSuggest,
                          icon: const Icon(
                            Icons.auto_awesome_outlined,
                            size: 18,
                          ),
                          label: Text(t.sf.item_suggest),
                        ),
                      ),
                    SettingRow(
                      Icons.account_balance_wallet_outlined,
                      split
                          ? t.sf.split_setup
                          : accounts[current.accountId] ??
                                (current.accountId == null
                                    ? t.sf.account
                                    : t.sf.split_unavailable),
                      () => _selectAccount(),
                      detail: split
                          ? current.payments
                                .map(
                                  (p) =>
                                      '${accounts[p.accountId] ?? t.sf.split_unavailable} · ${MinorUnits.rub(p.amountMinor)}',
                                )
                                .join('\n')
                          : transfer
                          ? t.sf.account_from
                          : null,
                    ),
                    if (transfer)
                      SettingRow(
                        Icons.call_received_rounded,
                        accounts[current.destinationId] ?? t.sf.select,
                        () => _selectAccount(destination: true),
                        detail: t.sf.account_to,
                      ),
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: TextButton.icon(
                            onPressed: _pickDate,
                            icon: const Icon(Icons.event_outlined, size: 18),
                            label: Text(dateLabel(current.date)),
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: TextButton.icon(
                            onPressed: _pickTime,
                            icon: const Icon(Icons.schedule_rounded, size: 18),
                            label: Text(
                              DateFormat.Hm('ru').format(current.date),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (current.hasReceipt) ...[
                      SettingRow(
                        Icons.receipt_long_outlined,
                        t.sf.receipt_fields,
                        _receiptFields,
                        detail:
                            current.fd == null &&
                                current.paymentMethod == null &&
                                current.discountMinor == 0
                            ? null
                            : [
                                if (current.fd != null)
                                  '${t.sf.fd} ${current.fd}',
                                if (current.paymentMethod != null)
                                  current.paymentMethod!,
                                if (current.discountMinor > 0)
                                  '${t.sf.discount} ${MinorUnits.rub(current.discountMinor)}',
                              ].join(' · '),
                      ),
                      SectionTitle(
                        '${t.sf.items} · ${items.length}',
                        action: t.sf.add,
                        onTap: _editLine,
                      ),
                      if (items.isEmpty)
                        Text(t.sf.receipt_empty, style: context.caption),
                      for (final (i, item) in items.indexed)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: item.inconsistentPrice
                              ? Text(
                                  t.sf.line_check,
                                  style: context.caption.copyWith(
                                    color: context.tones.error,
                                  ),
                                )
                              : Text(
                                  cats[item.categoryId]?.name ??
                                      t.sf.uncategorized,
                                ),
                          onTap: () => _editLine(i),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(MinorUnits.rub(item.totalMinor)),
                              IconButton(
                                icon: const Icon(
                                  Icons.remove_circle_outline_rounded,
                                ),
                                tooltip: t.sf.remove,
                                onPressed: () => setState(
                                  () => current = current.copyWith(
                                    items: items.toList()..removeAt(i),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (items.isNotEmpty)
                        Text(
                          '${t.sf.subtotal} · ${MinorUnits.rub(current.itemTotal)}',
                          style: context.caption,
                        ),
                    ],
                    if (!expanded)
                      TextButton.icon(
                        onPressed: () => setState(() => expanded = true),
                        icon: const Icon(Icons.expand_more_rounded),
                        label: Text(t.sf.more),
                      ),
                    if (expanded) ...[
                      if (expense)
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          title: Text(t.sf.one_off),
                          value: current.oneOff,
                          onChanged: (v) => setState(
                            () => current = current.copyWith(
                              oneOff: v,
                              subscription: v ? false : current.subscription,
                            ),
                          ),
                        ),
                      if (expense)
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          title: Text(t.sf.subscription),
                          value: current.subscription,
                          onChanged: (v) => setState(
                            () => current = current.copyWith(
                              subscription: v,
                              oneOff: v ? false : current.oneOff,
                            ),
                          ),
                        ),
                      if (current.hasReceipt &&
                          accounts.length >= 2 &&
                          !widget.existing &&
                          current.refundOf == null &&
                          !split)
                        SettingRow(
                          Icons.call_split_rounded,
                          t.sf.split,
                          _split,
                        ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: note,
                        maxLines: 2,
                        maxLength: 1000,
                        decoration: fieldDecoration(context, t.sf.note),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  error!,
                  style: TextStyle(color: context.tones.error),
                ),
              ),
            FilledButton(
              onPressed: _submit,
              style: FilledButton.styleFrom(minimumSize: const Size(0, 51)),
              child: Text(t.sf.save),
            ),
          ],
        ),
      ),
    );
  }
}

class LineEditor extends StatefulWidget {
  const LineEditor(this.categories, this.line, {super.key});
  final Map<String, CategoryInfo> categories;
  final LineItem? line;
  @override
  State<LineEditor> createState() => _LineEditorState();
}

class _LineEditorState extends State<LineEditor> {
  late final name = TextEditingController(text: widget.line?.name);
  late final total = TextEditingController(
    text: rawAmount(widget.line?.totalMinor),
  );
  late final price = TextEditingController(
    text: rawAmount(widget.line?.priceMinor),
  );
  late final qty = TextEditingController(
    text: rawQuantity(widget.line?.quantityMicros),
  );
  late final unit = TextEditingController(text: widget.line?.unit);
  late final discount = TextEditingController(
    text: rawAmount(widget.line?.discountMinor),
  );
  late String? categoryId = widget.line?.categoryId;
  String? error;
  @override
  void dispose() {
    for (final field in [name, total, price, qty, unit, discount]) {
      field.dispose();
    }
    super.dispose();
  }

  LineItem _input() => LineItem(
    name: name.text.trim(),
    totalMinor: MinorUnits.parse(total.text),
    normalizedName: name.text == widget.line?.name
        ? widget.line?.normalizedName
        : null,
    priceMinor: price.text.trim().isEmpty ? null : MinorUnits.parse(price.text),
    quantityMicros: qty.text.trim().isEmpty
        ? null
        : MinorUnits.parse(qty.text, digits: 6),
    unit: unit.text.trim().isEmpty ? null : unit.text.trim(),
    discountMinor: discount.text.trim().isEmpty
        ? 0
        : MinorUnits.parse(discount.text),
    categoryId: categoryId,
  );

  Widget _itemCheck(BuildContext context) {
    try {
      final item = _input();
      if (!item.inconsistentPrice) return const SizedBox.shrink();
      final expected = item.expectedMinor;
      final hint = expected == null
          ? t.sf.invalid
          : expected < 0
          ? t.sf.line_discount_high
          : t.sf.line_calculation(amount: MinorUnits.rub(expected));
      return Semantics(
        liveRegion: true,
        child: Text(
          hint,
          style: context.caption.copyWith(color: context.tones.error),
        ),
      );
    } on FormatException {
      return const SizedBox.shrink();
    }
  }

  void submit() {
    try {
      final item = _input();
      item.validate();
      Navigator.pop(context, item);
    } catch (_) {
      setState(() => error = t.sf.invalid);
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
    child: Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.sf.item, style: context.heading),
        TextField(
          controller: name,
          decoration: fieldDecoration(context, t.sf.item_name),
          textCapitalization: TextCapitalization.sentences,
        ),
        Row(
          children: [
            Expanded(child: NumberBox(qty, t.sf.quantity, money: false)),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: unit,
                decoration: fieldDecoration(context, t.sf.unit),
              ),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(child: NumberBox(price, t.sf.price)),
            const SizedBox(width: 12),
            Expanded(child: NumberBox(discount, t.sf.discount)),
          ],
        ),
        NumberBox(total, t.sf.total),
        ListenableBuilder(
          listenable: Listenable.merge([price, qty, discount, total]),
          builder: (context, _) => _itemCheck(context),
        ),
        SettingRow(
          categoryIcon(categoryId),
          widget.categories[categoryId]?.name ?? t.sf.category,
          () async {
            final id = await categoryPicker(
              context,
              widget.categories,
              categoryId,
            );
            if (id != null && mounted) setState(() => categoryId = id);
          },
        ),
        if (error != null)
          Text(error!, style: TextStyle(color: context.tones.error)),
        FilledButton(onPressed: submit, child: Text(t.sf.done)),
      ],
    ),
  );
}
