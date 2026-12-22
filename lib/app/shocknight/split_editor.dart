part of 'entry_editor.dart';

/// The last leg is the exact remainder. Earlier portions are always entered
/// as decimal strings and users explicitly choose an account for every leg.
class SplitEditor extends StatefulWidget {
  const SplitEditor({
    super.key,
    required this.accounts,
    required this.total,
    required this.first,
    required this.initial,
  });
  final Map<String, String> accounts;
  final int total;
  final String? first;
  final List<Payment> initial;
  @override
  State<SplitEditor> createState() => _SplitEditorState();
}

class _SplitEditorState extends State<SplitEditor> {
  late final ids = widget.initial.length > 1
      ? <String?>[for (final p in widget.initial) p.accountId]
      : <String?>[widget.first, null];
  late final inputs = List.generate(
    11,
    (i) => TextEditingController(
      text: i < widget.initial.length - 1
          ? rawAmount(widget.initial[i].amountMinor)
          : '',
    ),
  );
  bool invalid = false;
  int get limit => widget.accounts.length.clamp(2, 12);

  @override
  void dispose() {
    for (final c in inputs) {
      c.dispose();
    }
    super.dispose();
  }

  int? get remainder {
    try {
      final amounts = inputs
          .take(ids.length - 1)
          .map((c) => MinorUnits.parse(c.text))
          .toList();
      if (amounts.any((amount) => amount <= 0)) return null;
      return widget.total - MinorUnits.sum(amounts);
    } on FormatException {
      return null;
    }
  }

  Future<void> account(int index) async {
    final next = await choose<String>(context, t.sf.account, {
      for (final entry in widget.accounts.entries)
        if (!ids.contains(entry.key) || ids[index] == entry.key)
          entry.key: entry.value,
    }, selected: ids[index]);
    if (next != null && mounted) {
      setState(() {
        ids[index] = next;
        invalid = false;
      });
    }
  }

  void remove(int i) {
    if (ids.length <= 2) return;
    FocusScope.of(context).unfocus();
    setState(() {
      ids.removeAt(i);
      for (var j = i; j < ids.length - 1; j++) {
        inputs[j].text = inputs[j + 1].text;
      }
      inputs[ids.length - 1].clear();
      invalid = false;
    });
  }

  void submit() {
    final rest = remainder;
    if (rest == null ||
        rest <= 0 ||
        ids.toSet().length != ids.length ||
        ids.any((id) => !widget.accounts.containsKey(id))) {
      setState(() => invalid = true);
      return;
    }
    Navigator.pop(context, [
      for (final (i, id) in ids.indexed)
        Payment(
          id!,
          i == ids.length - 1 ? rest : MinorUnits.parse(inputs[i].text),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    final rest = remainder;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.split_setup, style: context.heading.copyWith(fontSize: 21)),
          const SizedBox(height: 6),
          Text(MinorUnits.rub(widget.total), style: context.subhead),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 10),
                  Text(s.split_note, style: context.caption),
                  for (final (i, id) in ids.indexed) ...[
                    SettingRow(
                      Icons.account_balance_wallet_outlined,
                      widget.accounts[id] ??
                          (id == null ? s.account : s.split_unavailable),
                      () => account(i),
                      trailing: ids.length <= 2
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.remove_circle_outline),
                              tooltip: s.remove,
                              onPressed: () => remove(i),
                            ),
                    ),
                    if (i != ids.length - 1)
                      NumberBox(
                        inputs[i],
                        s.amount,
                        key: ValueKey('split-input-$i'),
                        onChanged: (_) => setState(() => invalid = false),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 14),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(s.split_last, style: context.caption),
                            ),
                            Flexible(
                              child: Text(
                                rest == null ? '—' : MinorUnits.rub(rest),
                                textAlign: TextAlign.end,
                                style: context.subhead.copyWith(
                                  color: (rest ?? 1) > 0
                                      ? context.positive
                                      : context.tones.error,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                  if (ids.length < limit)
                    TextButton.icon(
                      onPressed: () => setState(() {
                        ids.add(null);
                        invalid = false;
                      }),
                      icon: const Icon(Icons.add_rounded),
                      label: Text(s.split_more),
                    ),
                  if (widget.initial.isNotEmpty)
                    TextButton(
                      onPressed: () => Navigator.pop(context, <Payment>[]),
                      child: Text(s.split_single),
                    ),
                ],
              ),
            ),
          ),
          if (invalid)
            Text(
              s.split_error,
              style: context.caption.copyWith(color: context.tones.error),
            ),
          const SizedBox(height: 6),
          FilledButton(onPressed: submit, child: Text(s.confirm)),
        ],
      ),
    );
  }
}
