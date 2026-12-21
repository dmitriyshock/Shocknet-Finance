import 'package:flutter/services.dart';
import 'package:monekin/core/database/services/shocknight/preferences.dart';

import 'components.dart';
import 'entry_editor.dart';

Map<String, String> get _targets => {
  'merchant': t.sf.merchant,
  'item': t.sf.item_name,
  'description': t.sf.description,
  'recipient': t.sf.rule_recipient,
  'sender': t.sf.rule_sender,
};

class PreferencesPage extends StatefulWidget {
  const PreferencesPage(this.db, {super.key, this.cards = false});
  final AppDB db;
  final bool cards;
  @override
  State<PreferencesPage> createState() => _PreferencesPageState();
}

class _PreferencesPageState extends State<PreferencesPage> {
  late final prefs = FinancePreferences(widget.db);
  late Future<UserChoices> future = prefs.load();
  void reload() => setState(() {
    future = prefs.load();
  });

  Future<void> edit(UserChoices view, {SfCard? card, SfRule? rule}) async {
    if (widget.cards && view.accounts.isEmpty) {
      inform(context, t.sf.select_account);
      return;
    }
    final result = await sheet<bool>(
      context,
      (_) => _Editor(prefs, view, card: card, rule: rule, cards: widget.cards),
    );
    if (result == true && mounted) reload();
  }

  Future<void> forget(Object value) async {
    final prompt = switch (value) {
      SfCard() => t.sf.card_forget,
      SfRule() => t.sf.rule_forget,
      _ => t.sf.rule_clear,
    };
    if (!await confirmAction(
      context,
      t.sf.remove,
      prompt,
      action: t.sf.remove,
    )) {
      return;
    }
    try {
      await prefs.forget(value);
      if (mounted) reload();
    } catch (_) {
      if (mounted) inform(context, t.sf.error);
    }
  }

  Widget clear(Object value) => IconButton(
    icon: const Icon(Icons.delete_outline_rounded),
    tooltip: t.sf.remove,
    onPressed: () => forget(value),
  );
  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    return FutureBuilder<UserChoices>(
      future: future,
      builder: (ctx, snap) {
        final view = snap.data;
        String cat(String? id) => view?.categories[id]?.name ?? s.unknown;
        return PageFrame(
          widget.cards ? s.card_list : s.rules,
          bottom: FilledButton.icon(
            onPressed: view == null ? null : () => edit(view),
            icon: const Icon(Icons.add_rounded),
            label: Text(widget.cards ? s.card_new : s.rule_new),
          ),
          body: snap.hasError
              ? Center(
                  child: TextButton(onPressed: reload, child: Text(s.retry)),
                )
              : view == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(17, 8, 17, 28),
                  children: [
                    Text(
                      widget.cards ? s.card_use : s.rule_explain,
                      style: context.caption,
                    ),
                    const SizedBox(height: 14),
                    if (widget.cards) ...[
                      if (view.cards.isEmpty)
                        Panel(child: Text(s.card_empty, style: context.subhead))
                      else
                        Panel(
                          padding: EdgeInsets.zero,
                          child: Column(
                            children: [
                              for (final card in view.cards)
                                SettingRow(
                                  Icons.credit_card_rounded,
                                  '${card.label}  •• ${card.suffix ?? '—'}',
                                  () => edit(view, card: card),
                                  detail: [
                                    view.accounts[card.accountId] ?? s.unknown,
                                    if (view.ambiguous.contains(card.suffix))
                                      s.card_conflict,
                                  ].join('\n'),
                                  trailing: clear(card),
                                ),
                            ],
                          ),
                        ),
                    ] else ...[
                      if (view.rules.isEmpty)
                        Panel(child: Text(s.rule_empty, style: context.subhead))
                      else
                        Panel(
                          padding: EdgeInsets.zero,
                          child: Column(
                            children: [
                              for (final rule in view.rules)
                                SettingRow(
                                  Icons.rule_rounded,
                                  rule.pattern,
                                  () => edit(view, rule: rule),
                                  detail:
                                      '${_targets[rule.target]} · ${rule.priority}\n${cat(rule.categoryId)}',
                                  trailing: clear(rule),
                                ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 22),
                      SectionTitle(s.rule_learned),
                      const SizedBox(height: 6),
                      Text(s.rule_learned_hint, style: context.caption),
                      const SizedBox(height: 12),
                      for (final c in view.corrections)
                        Panel(
                          padding: EdgeInsets.zero,
                          child: SettingRow(
                            Icons.history_rounded,
                            c.normalized,
                            null,
                            detail: [
                              if (c.previousId != null) cat(c.previousId),
                              cat(c.categoryId),
                            ].join(' → '),
                            trailing: clear(c),
                          ),
                        ),
                    ],
                  ],
                ),
        );
      },
    );
  }
}

class _Editor extends StatefulWidget {
  const _Editor(
    this.prefs,
    this.view, {
    required this.cards,
    this.card,
    this.rule,
  });
  final FinancePreferences prefs;
  final UserChoices view;
  final SfCard? card;
  final SfRule? rule;
  final bool cards;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final text = TextEditingController(
    text: widget.card?.label ?? widget.rule?.pattern,
  );
  late final number = TextEditingController(
    text: widget.cards
        ? widget.card?.suffix
        : (widget.rule?.priority ?? 100).toString(),
  );
  late String target = widget.rule?.target ?? 'merchant';
  late String? category = widget.rule?.categoryId;
  late String account =
      widget.card?.accountId ?? widget.view.accounts.keys.firstOrNull ?? '';
  String? message;
  bool busy = false;
  @override
  void dispose() {
    text.dispose();
    number.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      if (widget.cards) {
        await widget.prefs.putCard(
          id: widget.card?.id,
          account: account,
          label: text.text,
          suffix: number.text,
        );
      } else {
        await widget.prefs.putRule(
          id: widget.rule?.id,
          target: target,
          text: text.text,
          category: category ?? '',
          priority: int.tryParse(number.text) ?? -1,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        message = switch (e) {
          FormatException(message: 'same_card') => t.sf.card_same,
          FormatException(message: 'same_rule') => t.sf.rule_same,
          FormatException(message: 'card') => t.sf.card_alias,
          _ => reasonFor(e),
        };
      });
    }
  }

  Future<void> selectAccount() async {
    final result = await choose(
      context,
      t.sf.account,
      widget.view.accounts,
      selected: account,
    );
    if (result != null && mounted) setState(() => account = result);
  }

  Future<void> selectTarget() async {
    final result = await choose(
      context,
      t.sf.rule_match,
      _targets,
      selected: target,
    );
    if (result != null && mounted && result != target) {
      setState(() {
        target = result;
        category = null;
      });
    }
  }

  Future<void> selectCategory() async {
    final choices = {
      for (final entry in widget.view.categories.values)
        if (switch (target) {
          'item' || 'recipient' => entry.kind != 'I',
          'sender' => entry.kind != 'E',
          _ => true,
        })
          entry.id: [
            if (entry.parent != null)
              widget.view.categories[entry.parent]!.name,
            entry.name,
          ].join('  ·  '),
    };
    final result = await choose(
      context,
      t.sf.category,
      choices,
      selected: category,
    );
    if (mounted && result != null) setState(() => category = result);
  }

  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    final card = widget.cards;
    final editing = widget.card != null || widget.rule != null;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            editing
                ? s.edit
                : card
                ? s.card_new
                : s.rule_new,
            style: context.heading,
          ),
          const SizedBox(height: 13),
          if (card)
            Text(s.card_alias, style: context.caption)
          else
            SettingRow(
              Icons.search_rounded,
              _targets[target]!,
              selectTarget,
              detail: s.rule_match,
            ),
          const SizedBox(height: 13),
          TextField(
            controller: text,
            autocorrect: false,
            enableSuggestions: false,
            maxLength: card ? 48 : 160,
            decoration: fieldDecoration(
              context,
              card ? s.card_title : s.rule_text,
            ).copyWith(counterText: ''),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: number,
            keyboardType: TextInputType.number,
            maxLength: card ? 4 : 3,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: fieldDecoration(
              context,
              card ? s.card_last : s.rule_priority,
            ).copyWith(counterText: ''),
          ),
          const SizedBox(height: 10),
          if (card)
            SettingRow(
              Icons.account_balance_wallet_outlined,
              widget.view.accounts[account] ?? s.select_account,
              selectAccount,
              detail: s.account,
            )
          else
            SettingRow(
              Icons.category_outlined,
              widget.view.categories[category]?.name ?? s.category,
              selectCategory,
              detail: s.rule_current,
            ),
          if (message != null)
            Text(message!, style: TextStyle(color: context.tones.error)),
          const SizedBox(height: 12),
          FilledButton(onPressed: busy ? null : submit, child: Text(s.save)),
        ],
      ),
    );
  }
}
