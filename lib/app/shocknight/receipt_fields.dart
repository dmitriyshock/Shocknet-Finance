part of 'entry_editor.dart';

/// Edits the unposted copy only. An existing payment retains its strong
/// identifiers so editing a comment cannot detach a prior duplicate claim.
class _ReceiptFields extends StatefulWidget {
  const _ReceiptFields(this.draft, {required this.existing});
  final FinanceDraft draft;
  final bool existing;

  @override
  State<_ReceiptFields> createState() => _ReceiptFieldsState();
}

class _ReceiptFieldsState extends State<_ReceiptFields> {
  late final inn = TextEditingController(text: widget.draft.inn),
      drive = TextEditingController(text: widget.draft.fn),
      document = TextEditingController(text: widget.draft.fd),
      sign = TextEditingController(text: widget.draft.fp),
      method = TextEditingController(text: widget.draft.paymentMethod),
      discount = TextEditingController(
        text: widget.draft.discountMinor > 0
            ? rawAmount(widget.draft.discountMinor)
            : '',
      );
  String? error;

  @override
  void dispose() {
    for (final c in [inn, drive, document, sign, method, discount]) {
      c.dispose();
    }
    super.dispose();
  }

  String? value(TextEditingController c) {
    final s = c.text.trim();
    return s.isEmpty ? null : s;
  }

  void apply() {
    if (value(inn) != null && ![10, 12].contains(inn.text.length)) {
      setState(() => error = t.sf.inn_length);
      return;
    }
    try {
      final amount = value(discount) == null
          ? 0
          : MinorUnits.parse(discount.text);
      if (amount < 0) throw const FormatException('discount');
      Navigator.pop(
        context,
        widget.draft.copyWith(
          inn: value(inn),
          fn: value(drive),
          fd: value(document),
          fp: value(sign),
          paymentMethod: value(method),
          discountMinor: amount,
        ),
      );
    } on FormatException {
      setState(() => error = t.sf.invalid);
    }
  }

  Widget number(
    TextEditingController controller,
    String label,
    String key, {
    int length = 24,
  }) => TextField(
    key: ValueKey('receipt-$key'),
    readOnly: widget.existing,
    controller: controller,
    keyboardType: TextInputType.number,
    textInputAction: TextInputAction.next,
    inputFormatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(length),
    ],
    decoration: fieldDecoration(context, label),
  );

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
    padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
    child: Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.sf.receipt_fields, style: context.heading),
        Text(
          widget.existing ? t.sf.fiscal_fixed : t.sf.fiscal_tip,
          style: context.caption,
        ),
        number(inn, t.sf.inn, 'inn', length: 12),
        number(drive, t.sf.fiscal_drive, 'fn'),
        number(document, t.sf.fiscal_doc, 'fd'),
        number(sign, t.sf.fiscal_sign, 'fp'),
        TextField(
          key: const ValueKey('receipt-method'),
          controller: method,
          inputFormatters: [LengthLimitingTextInputFormatter(100)],
          textInputAction: TextInputAction.next,
          decoration: fieldDecoration(
            context,
            t.sf.receipt_method,
          ).copyWith(hintText: t.sf.receipt_payment_hint),
        ),
        NumberBox(
          discount,
          t.sf.discount,
          key: const ValueKey('receipt-discount'),
        ),
        if (error != null)
          Text(error!, style: TextStyle(color: context.tones.error)),
        FilledButton(onPressed: apply, child: Text(t.sf.confirm)),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.sf.cancel),
        ),
      ],
    ),
  );
}
