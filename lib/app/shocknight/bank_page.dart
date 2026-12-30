import 'dart:isolate';

import 'package:monekin/core/database/services/shocknight/preferences.dart';
import 'package:monekin/core/services/shocknight/bank_reader.dart';
import 'package:monekin/core/services/shocknight/documents.dart';

import 'cloud_ui.dart';
import 'components.dart';
import 'import_preview.dart';

String columnLabel(BankColumn key) => switch (key) {
  BankColumn.date => t.sf.date,
  BankColumn.time => t.sf.time,
  BankColumn.description => t.sf.description,
  BankColumn.kind => t.sf.bank_kind,
  BankColumn.amount => t.sf.amount,
  BankColumn.amountMinor => t.sf.bank_minor,
  BankColumn.debit => t.sf.bank_debit,
  BankColumn.credit => t.sf.bank_credit,
  BankColumn.status => t.sf.status,
  BankColumn.id => t.sf.bank_identifier,
  BankColumn.category => t.sf.category,
  BankColumn.currency => t.sf.bank_currency_field,
  BankColumn.card => t.sf.bank_card,
  BankColumn.inn => t.sf.inn,
};
String skipLabel(SkipReason why) => switch (why) {
  SkipReason.invalidDate => t.sf.bank_date,
  SkipReason.invalidAmount => t.sf.bank_amount,
  SkipReason.description => t.sf.bank_description,
  SkipReason.status => t.sf.bank_status,
  SkipReason.foreign => t.sf.bank_other_currency,
  SkipReason.conflict => t.sf.bank_conflict,
  _ => t.sf.invalid,
};

String statementExclusions(Map<SkipReason, int> counts) {
  final count = counts.values.fold(0, (a, b) => a + b);
  return [
    '${t.sf.bank_skipped} · $count',
    for (final item in counts.entries) '${skipLabel(item.key)} (${item.value})',
  ].join('\n');
}

Future<StatementResult> _extract(
  StatementTable table,
  ColumnMap columns,
  String account,
  bool invert,
  bool header,
  Map<String, String> cards,
) => Isolate.run(
  () => table.read(
    account: account,
    columns: columns,
    cards: cards,
    invertSign: invert,
    noHeader: !header,
  ),
);

class BankPage extends StatefulWidget {
  const BankPage(
    this.db, {
    super.key,
    this.initial,
    this.documents = const DeviceDocuments(),
  });
  final AppDB db;
  final DocumentInput? initial;
  final DeviceDocuments documents;
  @override
  State<BankPage> createState() => _BankPageState();
}

class _BankPageState extends State<BankPage> {
  List<StatementTable> tables = [];
  Map<String, String> accounts = {}, cards = {};
  bool busy = true;
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final prefs = FinancePreferences(widget.db);
      accounts = await prefs.accounts();
      cards = await prefs.cardLookup(accounts);
      if (!mounted) return;
      if (widget.initial != null) {
        await open(widget.initial);
        return;
      }
      if (accounts.isEmpty) error = t.sf.select_account;
    } catch (_) {
      error = t.sf.error;
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> open([DocumentInput? initial]) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final file = initial ?? await widget.documents.open('bank');
      if (file != null) {
        final parsed = await BankReader.load(file, documents: widget.documents);
        if (mounted) tables = parsed;
      }
    } catch (e) {
      if (mounted) {
        error = switch (e) {
          UnreadableStatement(:final reasons) => [
            t.sf.bank_no_post,
            statementExclusions(reasons),
            t.sf.bank_pdf,
          ].join('\n'),
          FormatException(message: 'formula' || 'relationship' || 'zip_path') =>
            t.sf.bank_active,
          _ => t.sf.bank_unknown,
        };
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PageFrame(
    t.sf.statement,
    actions: [
      if (!busy && tables.isNotEmpty)
        IconButton(
          tooltip: t.sf.bank_pick,
          onPressed: open,
          icon: const Icon(Icons.folder_open_rounded),
        ),
    ],
    body: busy
        ? BusyBody(t.sf.reading)
        : error != null || tables.isEmpty
        ? ListView(
            padding: const EdgeInsets.fromLTRB(17, 12, 17, 20),
            children: [
              Panel(
                color: Palette.navy,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.account_balance_outlined,
                      color: Palette.mint,
                      size: 35,
                    ),
                    const SizedBox(height: 22),
                    Text(
                      t.sf.bank_formats,
                      style: context.subhead.copyWith(
                        fontSize: 19,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 9),
                    Text(
                      t.sf.bank_secure,
                      style: context.caption.copyWith(
                        color: const Color(0xffcfdefb),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Text(t.sf.bank_help),
              const SizedBox(height: 15),
              Text(t.sf.bank_receipt_link, style: context.caption),
              const SizedBox(height: 8),
              Text(t.sf.bank_pdf, style: context.caption),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 18),
                  child: Text(
                    error!,
                    style: TextStyle(color: context.tones.error),
                  ),
                ),
            ],
          )
        : StatementMapping(
            widget.db,
            tables,
            accounts,
            cards,
            key: ObjectKey(tables),
          ),
    bottom: busy || tables.isNotEmpty && error == null || accounts.isEmpty
        ? null
        : FilledButton.icon(
            onPressed: open,
            icon: const Icon(Icons.file_open_outlined),
            label: Text(t.sf.bank_pick),
          ),
  );
}

class StatementMapping extends StatefulWidget {
  const StatementMapping(
    this.db,
    this.tables,
    this.accounts,
    this.cards, {
    super.key,
  });
  final AppDB db;
  final List<StatementTable> tables;
  final Map<String, String> accounts, cards;
  @override
  State<StatementMapping> createState() => _MappingState();
}

class _MappingState extends State<StatementMapping> {
  late StatementTable table =
      widget.tables.where((e) => mapped(e.defaults)).firstOrNull ??
      widget.tables.first;
  late ColumnMap columns = Map.of(table.defaults);
  late String? account = widget.accounts.keys.firstOrNull;
  bool invert = false, header = true, useCards = false;
  bool get ready => account != null && mapped(columns);
  String description(int index) {
    final list = table.sheet.rows;
    final start = header ? table.headerIndex + 1 : 0;
    final example = list.elementAtOrNull(start)?.elementAtOrNull(index) ?? '';
    final label = table.headers[index];
    String mask(String raw) => raw.replaceAllMapped(
      RegExp(r'\d{10,}'),
      (m) => '•••• ${m[0]!.substring(m[0]!.length - 4)}',
    );
    return [
      if (header && label.isNotEmpty) mask(label) else '#${index + 1}',
      if (example.isNotEmpty) mask(example),
    ].join(' · ');
  }

  Future<void> assign(BankColumn field) async {
    final index = await choose<int>(context, columnLabel(field), {
      -1: t.sf.bank_unassigned,
      for (int i = 0; i < table.headers.length; i++) i: description(i),
    }, selected: columns[field] ?? -1);
    if (index == null || !mounted) return;
    setState(() {
      if (index < 0) {
        columns.remove(field);
        return;
      }
      columns.removeWhere((k, v) => v == index);
      if (field == BankColumn.amount || field == BankColumn.amountMinor) {
        columns.removeWhere(
          (k, v) => const {
            BankColumn.amount,
            BankColumn.amountMinor,
            BankColumn.credit,
            BankColumn.debit,
          }.contains(k),
        );
      } else if (field == BankColumn.debit || field == BankColumn.credit) {
        columns.remove(BankColumn.amount);
        columns.remove(BankColumn.amountMinor);
      }
      columns[field] = index;
    });
  }

  Future<void> preview() async {
    if (!ready) return;
    try {
      final result = await whileBusy(
        context,
        t.sf.reading,
        () => _extract(
          table,
          columns,
          account!,
          invert,
          header,
          useCards ? widget.cards : {},
        ),
      );
      if (!mounted) return;
      final skipped = <SkipReason, List<int>>{};
      for (final item in result.skipped.entries) {
        (skipped[item.value] ??= <int>[]).add(item.key);
      }
      final warning = [
        if (table.format == BankFormat.pdf) t.sf.bank_pdf,
        if (table.exclusions.isNotEmpty) statementExclusions(table.exclusions),
        if (skipped.isNotEmpty) t.sf.bank_currency,
        for (final e in skipped.entries)
          '${skipLabel(e.key)} (${e.value.length}) · ${t.sf.bank_rows} ${e.value.take(12).join(', ')}${e.value.length > 12 ? '…' : ''}',
        if (result.drafts.any((d) => d.needsReview)) t.sf.bank_confirm,
      ].join('\n');
      if (result.drafts.isEmpty) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(t.sf.bank_no_post),
            content: SingleChildScrollView(
              child: Text(warning.isEmpty ? t.sf.bank_adjust : warning),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.sf.close),
              ),
            ],
          ),
        );
        return;
      }
      final saved = await previewDrafts(
        context,
        widget.db,
        result.drafts,
        warning: warning.isEmpty ? null : warning,
        title: t.sf.bank_preview,
      );
      if (saved && mounted) Navigator.maybePop(context);
    } catch (e) {
      if (mounted) inform(context, reasonFor(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final name =
        (table.tbank ? '${t.sf.t_bank} · ' : '') +
        table.format.name.toUpperCase();
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
            children: [
              Panel(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  children: [
                    SettingRow(
                      Icons.table_chart_outlined,
                      name,
                      widget.tables.length < 2
                          ? null
                          : () async {
                              final sheet = await choose<StatementTable>(
                                context,
                                t.sf.bank_sheet,
                                {
                                  for (final s in widget.tables)
                                    s: s.sheet.title,
                                },
                                selected: table,
                              );
                              if (sheet != null && mounted) {
                                setState(() {
                                  table = sheet;
                                  columns = Map.of(sheet.defaults);
                                  header = true;
                                });
                              }
                            },
                      detail:
                          '${table.sheet.title} · ${t.sf.bank_rows} ${table.sheet.rows.length - (header ? table.headerIndex + 1 : 0)}',
                    ),
                    SettingRow(
                      Icons.account_balance_wallet_outlined,
                      widget.accounts[account] ?? t.sf.select_account,
                      () async {
                        final key = await choose<String>(
                          context,
                          t.sf.account,
                          widget.accounts,
                          selected: account,
                        );
                        if (key != null && mounted) {
                          setState(() => account = key);
                        }
                      },
                      detail: t.sf.bank_account,
                    ),
                    if (widget.cards.isNotEmpty &&
                        columns.containsKey(BankColumn.card))
                      SwitchListTile(
                        value: useCards,
                        onChanged: (v) => setState(() => useCards = v),
                        title: Text(t.sf.bank_card_match),
                      ),
                    if ([
                      BankFormat.csv,
                      BankFormat.xlsx,
                    ].contains(table.format))
                      SwitchListTile(
                        value: header,
                        onChanged: (v) => setState(() => header = v),
                        title: Text(t.sf.bank_has_header),
                      ),
                    if (columns.containsKey(BankColumn.amount) ||
                        columns.containsKey(BankColumn.amountMinor))
                      SwitchListTile(
                        value: invert,
                        onChanged: (v) => setState(() => invert = v),
                        title: Text(t.sf.bank_invert),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              SectionTitle(
                t.sf.bank_columns,
                action: t.sf.reset,
                onTap: () => setState(() => columns = Map.of(table.defaults)),
              ),
              Text(
                ready ? t.sf.bank_receipt_link : t.sf.bank_missing,
                style: context.caption.copyWith(
                  color: ready ? null : context.tones.error,
                ),
              ),
              const SizedBox(height: 10),
              Panel(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  children: [
                    for (final field in BankColumn.values)
                      ListTile(
                        onTap: () => assign(field),
                        title: Text(
                          columnLabel(field),
                          style: context.subhead.copyWith(fontSize: 15),
                        ),
                        subtitle: Text(
                          columns[field] == null
                              ? t.sf.bank_unassigned
                              : description(columns[field]!),
                          style: context.caption,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(Icons.expand_more_rounded),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(17, 6, 17, 12),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: ready ? preview : null,
              child: Text(t.sf.bank_preview),
            ),
          ),
        ),
      ],
    );
  }
}
