import 'package:monekin/core/database/services/shocknight/export_service.dart';
import 'package:monekin/core/services/shocknight/documents.dart';
import 'package:share_plus/share_plus.dart';

import 'cloud_ui.dart';
import 'components.dart';
import 'operations_panel.dart';

class ExportPage extends StatefulWidget {
  const ExportPage(
    this.db, {
    super.key,
    this.initial,
    this.filter = const ReportFilter(),
    this.kind,
    this.comparison,
    this.documents = const DeviceDocuments(),
  });
  final AppDB db;
  final ReportWindow? initial, comparison;
  final ReportFilter filter;
  final FlowKind? kind;
  final DeviceDocuments documents;
  @override
  State<ExportPage> createState() => _ExportPageState();
}

class _ExportPageState extends State<ExportPage> {
  late final exporter = ExportService(widget.db);
  late ReportWindow window =
      widget.initial ?? ReportWindow.forDate(DateTime.now());
  late ReportWindow? comparison = widget.comparison;
  late ReportFilter filter = widget.filter;
  late FlowKind? kind = widget.kind;
  ExportFormat format = ExportFormat.pdf;
  bool details = true,
      notes = false,
      full = false,
      compare = true,
      working = false;
  bool get history => format == ExportFormat.json && full;
  bool get canCompare =>
      window.unit != WindowUnit.all &&
      (format == ExportFormat.pdf || format == ExportFormat.xlsx);
  late Future<ReportData> data = load();
  Future<ReportData> load() => exporter.read(
    window,
    filter: filter,
    details: details,
    notes: notes,
    kind: kind,
    comparison: comparison,
    compare: canCompare && compare,
  );
  int get filters =>
      filter.accounts.length +
      filter.categories.length +
      filter.exclude.length +
      [
        kind != null,
        filter.query.isNotEmpty,
        filter.skipOneOff,
        filter.receiptsOnly,
        filter.subscriptionsOnly,
      ].where((v) => v).length;
  void change(VoidCallback apply) {
    if (working) return;
    setState(() {
      apply();
      if (!history) data = load();
    });
  }

  Future<void> output(bool share, ReportData? ready) async {
    if (working || (ready == null && !history)) return;
    if (share || history) {
      final ok = await confirmAction(
        context,
        share ? t.sf.export_ask : t.sf.export_json,
        [
          if (history) t.sf.export_json_help,
          share ? t.sf.export_external : t.sf.export_info,
        ].join('\n\n'),
        action: share ? t.sf.share : t.sf.export_save,
      );
      if (!ok || !mounted) return;
    }
    setState(() {
      working = true;
    });
    try {
      final file = await whileBusy(
        context,
        t.sf.export_build,
        () => history ? exporter.fullHistory() : ready!.build(format),
      );
      if (!mounted) return;
      if (share) {
        final response = await SharePlus.instance.share(
          ShareParams(
            title: t.sf.export_report,
            files: [
              XFile.fromData(file.bytes, mimeType: file.mime, name: file.name),
            ],
            fileNameOverrides: [file.name],
          ),
        );
        if (response.status != ShareResultStatus.unavailable) return;
      }
      final saved = await widget.documents.save(
        file.name,
        file.mime,
        file.bytes,
      );
      if (saved && mounted) inform(context, t.sf.export_file_ok);
    } on FormatException catch (e) {
      if (mounted) {
        inform(
          context,
          e.message == 'limit' || e.message == 'too_large'
              ? t.sf.export_many
              : t.sf.invalid,
        );
      }
    } catch (_) {
      if (mounted) inform(context, t.sf.error);
    } finally {
      if (mounted) {
        setState(() {
          working = false;
        });
      }
    }
  }

  Widget toggle(
    IconData icon,
    String name,
    bool active,
    ValueChanged<bool> update, {
    String? hint,
  }) => SettingRow(
    icon,
    name,
    () => change(() => update(!active)),
    detail: hint,
    trailing: Switch(value: active, onChanged: (v) => change(() => update(v))),
  );
  String get description => switch (format) {
    ExportFormat.pdf => t.sf.export_readable,
    ExportFormat.xlsx => t.sf.export_sheets,
    ExportFormat.csv => t.sf.export_table,
    ExportFormat.json => t.sf.export_structured,
  };
  Widget summary(ReportData loaded) {
    final r = loaded.report;
    return Panel(
      color: Palette.navy,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${t.sf.transactions} · ${r.entries.length}',
            style: context.subhead.copyWith(color: Palette.mint),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              for (final e in [
                (t.sf.incomes, r.income),
                (t.sf.expenses, r.expense),
              ])
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        e.$1,
                        style: context.caption.copyWith(color: Palette.sky),
                      ),
                      Amount(
                        e.$2,
                        style: context.heading.copyWith(
                          fontSize: 19,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          if (r.entries.isEmpty) ...[
            const SizedBox(height: 8),
            Text(
              t.sf.export_no_rows,
              style: context.caption.copyWith(color: Palette.sky),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<ReportData>(
    future: data,
    builder: (context, snapshot) {
      final ready = snapshot.connectionState == ConnectionState.done
          ? snapshot.data
          : null;
      final enabled =
          !working && (history || ready?.report.entries.isNotEmpty == true);
      return PageFrame(
        t.sf.export_report,
        bottom: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton.icon(
              onPressed: enabled ? () => output(false, ready) : null,
              icon: const Icon(Icons.file_download_outlined),
              label: Text(t.sf.export_save),
            ),
            TextButton.icon(
              onPressed: enabled ? () => output(true, ready) : null,
              icon: const Icon(Icons.ios_share_rounded, size: 19),
              label: Text(t.sf.export_chat),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
          children: [
            SectionTitle(t.sf.export_format),
            const SizedBox(height: 8),
            Row(
              children: [
                for (final item in ExportFormat.values)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Semantics(
                        selected: format == item,
                        button: true,
                        child: Material(
                          color: item == format
                              ? context.tones.primary
                              : context.panelColor,
                          borderRadius: BorderRadius.circular(14),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => change(() {
                              format = item;
                              full = false;
                            }),
                            child: SizedBox(
                              height: 48,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                ),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    item.name.toUpperCase(),
                                    style: context.subhead.copyWith(
                                      color: format == item
                                          ? context.tones.onPrimary
                                          : context.tones.onSurface,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 9),
            Text(description, style: context.caption),
            const SizedBox(height: 16),
            if (format == ExportFormat.json) ...[
              Panel(
                padding: EdgeInsets.zero,
                child: toggle(
                  Icons.history_rounded,
                  t.sf.export_json,
                  full,
                  (v) => full = v,
                  hint: full ? t.sf.export_json_help : null,
                ),
              ),
              const SizedBox(height: 14),
            ],
            if (!history) ...[
              PeriodControl(
                window,
                (value) => change(() {
                  window = value;
                  comparison = null;
                }),
              ),
              const SizedBox(height: 12),
              Panel(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    SettingRow(
                      Icons.tune_rounded,
                      t.sf.filters,
                      () async {
                        final v = await selectFilters(
                          context,
                          widget.db,
                          filter,
                        );
                        if (v != null && mounted) change(() => filter = v);
                      },
                      detail: filters == 0
                          ? t.sf.export_unfiltered
                          : '${t.sf.export_filter_count} · $filters',
                    ),
                    if (filters > 0)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () => change(() {
                            filter = const ReportFilter();
                            kind = null;
                          }),
                          icon: const Icon(Icons.clear_all_rounded),
                          label: Text(
                            [
                              if (kind != null) flowTitle(kind!),
                              if (filter.query.isNotEmpty) filter.query,
                              t.sf.reset,
                            ].join(' · '),
                          ),
                        ),
                      ),
                    toggle(
                      Icons.receipt_long_outlined,
                      t.sf.export_details,
                      details,
                      (v) => details = v,
                    ),
                    toggle(
                      Icons.notes_rounded,
                      t.sf.export_notes,
                      notes,
                      (v) => notes = v,
                    ),
                    if (canCompare)
                      toggle(
                        Icons.compare_arrows_rounded,
                        t.sf.compare,
                        compare,
                        (v) => compare = v,
                        hint: compare
                            ? reportPeriod(comparison ?? window.shift(-1))
                            : null,
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              if (ready != null)
                summary(ready)
              else if (snapshot.hasError)
                TextButton(
                  onPressed: () => change(() {}),
                  child: Text(t.sf.retry),
                )
              else
                const LinearProgressIndicator(),
              const SizedBox(height: 10),
              Text(
                filters == 0 ? t.sf.export_hint : t.sf.export_partial,
                style: context.caption,
              ),
            ],
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lock_open_outlined, color: context.muted, size: 17),
                const SizedBox(width: 8),
                Expanded(child: Text(t.sf.export_info, style: context.caption)),
              ],
            ),
          ],
        ),
      );
    },
  );
}
