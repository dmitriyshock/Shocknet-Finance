import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:monekin/core/database/services/shocknight/backup_service.dart';
import 'package:monekin/core/database/services/user-setting/app_lock_service.dart';
import 'package:monekin/core/services/shocknight/documents.dart';
import 'package:monekin/core/services/shocknight/protected_file.dart';

import 'analysis_panel.dart';
import 'backup_page.dart';
import 'bank_page.dart';
import 'chat_panel.dart';
import 'cloud_ui.dart';
import 'components.dart';
import 'entry_editor.dart';
import 'export_page.dart';
import 'finance_settings.dart';
import 'gmail_page.dart';
import 'home_panel.dart';
import 'operations_panel.dart';
import 'receipt_flow.dart';
import 'receipts_panel.dart';
import 'voice_page.dart';

enum SharedDocument { receipt, bank, voice, restore, choose }

/// Route by content first. Import or restoration still requires a preview.
SharedDocument identifySharedDocument(DocumentInput doc) {
  final prefix = utf8
      .decode(doc.bytes.take(2048).toList(), allowMalformed: true)
      .trimLeft();
  if (ProtectedFile.supported(doc.bytes) ||
      prefix.startsWith('SQLite format 3\u0000') ||
      (prefix.startsWith('{') &&
          RegExp(r'"format"\s*:\s*"shock(?:net|night)\.history"')
              .hasMatch(prefix))) {
    return SharedDocument.restore;
  }
  if (doc.audioExtension != null) return SharedDocument.voice;
  if (doc.kind == DocumentKind.spreadsheet ||
      doc.type == 'text/csv' ||
      doc.type == 'application/csv') {
    return SharedDocument.bank;
  }
  if (doc.kind == DocumentKind.pdf) return SharedDocument.choose;
  if (doc.kind == DocumentKind.text &&
      (prefix.startsWith('[') || prefix.startsWith('{')) &&
      !RegExp(r'"(?:format|receipt|ticket|totalSum)"\s*:').hasMatch(prefix)) {
    return SharedDocument.choose;
  }
  if (RegExp(
    r'(?:дата операции|сумма платежа|сумма операции)[",;\t]',
    caseSensitive: false,
  ).hasMatch(prefix)) {
    return SharedDocument.bank;
  }
  return SharedDocument.receipt;
}

class FinanceShell extends StatefulWidget {
  const FinanceShell(
    this.db, {
    super.key,
    this.documents = const DeviceDocuments(),
  });
  final AppDB db;
  final DeviceDocuments documents;
  @override
  State<FinanceShell> createState() => FinanceShellState();
}

class FinanceShellState extends State<FinanceShell>
    with WidgetsBindingObserver {
  int index = 0, revision = 0;
  final seen = <int>{0};
  final versions = List<int>.filled(5, 0);
  bool _pendingAdd = false, _pendingDocument = true, _handling = false;
  DocumentInput? _deferred;
  final _lock = AppLockService.instance.isLocked;
  StreamSubscription<int>? _subscription;
  late Future<_Dashboard> _home = _loadHome();
  AppDB get db => widget.db;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lock.addListener(_schedule);
    widget.documents.onShare(_incoming);
    _subscription = db
        .watchFinances()
        .skip(1)
        .listen(
          (_) {
            _refresh();
          },
          onError: (Object _) {
            if (mounted) inform(context, t.sf.error);
          },
        );
    _schedule();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lock.removeListener(_schedule);
    widget.documents.onShare(null);
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {
      versions[index] = ++revision;
      if (index == 0) _home = _loadHome();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // A WorkManager engine writes through a separate SQLite connection.
      db.markTablesUpdated({
        db.transactions,
        db.accounts,
        db.sfReceipts,
        db.sfItems,
        db.sfLedger,
        db.sfImports,
        db.sfSync,
        db.sfSettings,
      });
      _pendingDocument = true;
      _schedule();
    }
  }

  bool get _blocked =>
      !mounted ||
      _lock.value ||
      (WidgetsBinding.instance.lifecycleState != null &&
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed);
  void _schedule() {
    if (_blocked) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_drain());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void quickAdd() {
    _pendingAdd = true;
    _schedule();
  }

  Future<void> _incoming() async {
    _pendingDocument = true;
    _schedule();
  }

  Future<void> _drain() async {
    if (_handling || _blocked) return;
    _handling = true;
    try {
      while (!_blocked &&
          (_pendingDocument || _pendingAdd || _deferred != null)) {
        if (_pendingDocument || _deferred != null) {
          _pendingDocument = false;
          final file = _deferred ?? await widget.documents.incoming();
          _deferred = file;
          if (!mounted || _blocked) return;
          if (file == null) continue;
          _deferred = null;
          var kind = identifySharedDocument(file);
          if (kind == SharedDocument.choose) {
            final selected = await choose<SharedDocument>(
              context,
              t.sf.import_file,
              {
                SharedDocument.receipt: t.sf.receipt,
                SharedDocument.bank: t.sf.statement,
              },
            );
            if (selected == null || !mounted) continue;
            kind = selected;
          }
          if (_blocked) {
            _deferred = file;
            return;
          }
          if (!mounted) return;
          switch (kind) {
            case SharedDocument.restore:
              await RouteUtils.pushRoute(BackupPage(db, initial: file));
            case SharedDocument.voice:
              await RouteUtils.pushRoute(VoicePage(db, initial: file));
            case SharedDocument.bank:
              await RouteUtils.pushRoute(BankPage(db, initial: file));
            case SharedDocument.receipt:
              await importReceipt(context, db, file, files: widget.documents);
            case SharedDocument.choose:
              break;
          }
        } else {
          _pendingAdd = false;
          if (mounted) await enterPayment(context, db);
        }
      }
    } on MissingPluginException {
      // Only the Android host advertises receive/share and recording.
    } on PlatformException catch (e) {
      if (mounted) {
        inform(context, switch (e.code) {
          'share_limit' => t.sf.share_limit,
          'limit' => t.sf.too_large,
          _ => t.sf.invalid,
        });
      }
    } catch (e) {
      if (mounted) inform(context, reasonFor(e));
    } finally {
      _handling = false;
      if (!_blocked && (_pendingDocument || _pendingAdd)) _schedule();
    }
  }

  void select(int value) {
    if (index == value) return;
    FocusScope.of(context).unfocus();
    setState(() {
      index = value;
      seen.add(index);
      if (index == 0) _home = _loadHome();
      versions[index] = revision;
    });
  }

  void _gmail() => RouteUtils.pushRoute(GmailPage(db));
  void _receipt() =>
      receiptMenu(context, db, gmail: _gmail, files: widget.documents);

  Future<_Dashboard> _loadHome() => db.transaction(() async {
    final period = ReportWindow.forDate(DateTime.now());
    final report = await AnalyticsService(db).report(period);
    final rows = await db.select(db.sfSync).get();
    final last = await db.option(BackupService.localStamp);
    return (report: report, rows: rows, local: last);
  });

  String _status(_Dashboard view, String service) {
    final list = view.rows
        .where((row) => row.id.startsWith('$service:'))
        .toList();
    for (final row in list) {
      if (row.lastError != null || row.nextPage != null) return syncLabel(row);
    }
    final times = [
      for (final row in list) DateTime.tryParse(row.lastSuccess ?? ''),
      if (service == 'drive') DateTime.tryParse(view.local ?? ''),
    ].whereType<DateTime>().toList()..sort();
    if (times.isEmpty) return list.isEmpty ? t.sf.disconnected : t.sf.never;
    return dateLabel(times.last.toLocal(), time: true);
  }

  Widget _dashboard() => FutureBuilder<_Dashboard>(
    future: _home,
    builder: (ctx, snap) {
      if (snap.hasError) {
        return Center(
          child: EmptyNotice(
            Icons.error_outline,
            t.sf.attention,
            t.sf.error,
            action: OutlinedButton(
              onPressed: _refresh,
              child: Text(t.sf.retry),
            ),
          ),
        );
      }
      final data = snap.data;
      if (data == null) return const Center(child: CircularProgressIndicator());
      return HomePanel(
        db,
        data.report,
        tab: select,
        openMenu: () => RouteUtils.pushRoute(FinanceSettingsPage(db)),
        voice: () => RouteUtils.pushRoute(VoicePage(db)),
        receipt: _receipt,
        gmail: _gmail,
        backup: () => RouteUtils.pushRoute(BackupPage(db)),
        gmailState: _status(data, 'gmail'),
        backupState: _status(data, 'drive'),
      );
    },
  );

  Widget _content(int i) => switch (i) {
    0 => _dashboard(),
    1 => OperationsPanel(
      db,
      versions[i],
      onStatement: () => RouteUtils.pushRoute(BankPage(db)),
      onExport: (w, f, k) =>
          RouteUtils.pushRoute(ExportPage(db, initial: w, filter: f, kind: k)),
    ),
    2 => ReceiptsPanel(db, versions[i], onReceipt: _receipt, onGmail: _gmail),
    3 => AnalysisPanel(
      db,
      versions[i],
      onExport: (w, f, c) => RouteUtils.pushRoute(
        ExportPage(db, initial: w, filter: f, comparison: c),
      ),
    ),
    _ => ChatPanel(db),
  };

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: index == 0,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && index != 0) select(0);
    },
    child: Scaffold(
      backgroundColor: context.pageColor,
      body: SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: IndexedStack(
              index: index,
              sizing: StackFit.expand,
              children: [
                for (int i = 0; i < 5; i++)
                  TickerMode(
                    enabled: index == i,
                    child: ExcludeFocus(
                      excluding: index != i,
                      child: seen.contains(i)
                          ? _content(i)
                          : const SizedBox.shrink(),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: MediaQuery.viewInsetsOf(context).bottom > 0
          ? null
          : _Navigation(index, select),
    ),
  );
}

typedef _Dashboard = ({
  FinanceReport report,
  List<SfSyncData> rows,
  String? local,
});

class _Navigation extends StatelessWidget {
  const _Navigation(this.current, this.select);
  final int current;
  final ValueChanged<int> select;
  @override
  Widget build(BuildContext context) {
    final items = [
      (t.sf.home, Icons.home_outlined, Icons.home_rounded),
      (t.sf.transactions, Icons.swap_horiz_rounded, Icons.swap_horiz_rounded),
      (t.sf.receipts, Icons.receipt_long_outlined, Icons.receipt_long_rounded),
      (t.sf.analysis, Icons.donut_large_rounded, Icons.donut_small_rounded),
      (t.sf.chat, Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
    ];
    return Material(
      color: context.panelColor,
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(5, 7, 5, 7),
              child: Row(
                children: [
                  for (final (i, entry) in items.indexed)
                    Expanded(
                      child: Semantics(
                        selected: i == current,
                        button: true,
                        label: i == 4 ? t.sf.assistant : entry.$1,
                        child: ExcludeSemantics(
                          child: InkWell(
                            key: ValueKey('finance-tab-$i'),
                            onTap: () => select(i),
                            borderRadius: BorderRadius.circular(20),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOutCubic,
                                  width: i == current ? 50 : 34,
                                  height: 30,
                                  decoration: BoxDecoration(
                                    color: i == current
                                        ? context.tones.primaryContainer
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(18),
                                  ),
                                  child: Icon(
                                    i == current ? entry.$3 : entry.$2,
                                    size: 22,
                                    color: i == current
                                        ? context.tones.onPrimaryContainer
                                        : context.muted,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      entry.$1,
                                      maxLines: 1,
                                      style: context.caption.copyWith(
                                        height: 1.15,
                                        fontSize: 11.5,
                                        color: i == current
                                            ? context.tones.onSurface
                                            : context.muted,
                                        fontWeight: i == current
                                            ? FontWeight.w800
                                            : FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
