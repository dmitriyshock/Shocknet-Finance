import 'package:monekin/core/database/backup/auto_backup_service.dart';
import 'package:monekin/core/database/services/shocknight/backup_service.dart';
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/history_service.dart';
import 'package:monekin/core/database/services/shocknight/legacy_import.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/services/shocknight/documents.dart';
import 'package:monekin/core/services/shocknight/drive_api.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/protected_file.dart';
import 'package:monekin/main.dart' show appStateKey;

import 'cloud_ui.dart';
import 'components.dart';
import 'entry_editor.dart';

typedef _DriveAccount = ({SfSyncData row, String? email});
typedef _BackupView = ({
  List<_DriveAccount> drive,
  DateTime? stamp,
  bool recovery,
});
Map<int, String> get frequencyOptions => {
  720: t.sf.backup_twice,
  1440: t.sf.backup_daily,
  4320: t.sf.backup_three,
  10080: t.sf.backup_weekly,
  43200: t.sf.backup_monthly,
};

String backupFailure(Object e) {
  if (e is ServiceFailure) {
    return cloudReason(
      e.code == 'integrity' || e.code == 'backup_password'
          ? e.code
          : CloudLinks.errorCode(e),
    );
  }
  if (e is FormatException) {
    return switch (e.message) {
      'changed' => t.sf.changed,
      'too_large' => t.sf.backup_large,
      'history_version' => t.sf.backup_version,
      _ => t.sf.backup_integrity,
    };
  }
  return t.sf.backup_error;
}

class BackupPage extends StatefulWidget {
  const BackupPage(
    this.db, {
    super.key,
    this.service,
    this.initial,
    this.documents = const DeviceDocuments(),
  });
  final AppDB db;
  final BackupService? service;
  final DocumentInput? initial;
  final DeviceDocuments documents;
  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  late final backup = widget.service ?? BackupService(CloudLinks(widget.db));
  CloudLinks get links => backup.links;
  late Future<_BackupView> data = load();
  bool working = false;

  @override
  void initState() {
    super.initState();
    if (widget.initial != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) run(() => restoreFile(widget.initial));
      });
    }
  }

  @override
  void dispose() {
    if (widget.service == null) backup.close();
    super.dispose();
  }

  Future<_BackupView> load() async {
    final configurations = await links.accounts(GoogleService.drive);
    final local = DateTime.tryParse(
      await widget.db.option(BackupService.localStamp) ?? '',
    );
    bool available = false;
    try {
      available = await backup.recovery.available();
    } catch (_) {}
    return (
      drive: [
        for (final s in configurations)
          (row: s, email: await links.email(s.id)),
      ],
      stamp: local?.toLocal(),
      recovery: available,
    );
  }

  void refresh() {
    if (mounted) {
      setState(() {
        data = load();
      });
    }
  }

  Future<void> run(Future<void> Function() task) async {
    if (working) return;
    setState(() => working = true);
    try {
      await task();
    } catch (e) {
      if (mounted && !(e is ServiceFailure && e.code == 'cancel')) {
        inform(context, backupFailure(e));
      }
    } finally {
      if (mounted) {
        setState(() {
          working = false;
          data = load();
        });
      }
    }
  }

  Future<String?> password({bool existing = false, bool remember = false}) =>
      sheet<String>(
        context,
        (_) => BackupPassword(existing: existing, remember: remember),
      );

  Future<void> local() async {
    final pass = await password();
    if (pass == null || !mounted) return;
    final bytes = await whileBusy(
      context,
      t.sf.backup_processing,
      () => backup.encrypted(pass),
    );
    if (!mounted) return;
    final stamp = DateTime.now()
        .toIso8601String()
        .substring(0, 19)
        .replaceAll(':', '-');
    if (!await widget.documents.save(
      'Shocknet-$stamp.snb',
      'application/octet-stream',
      bytes,
    )) {
      return;
    }
    await widget.db.putOption(BackupService.localStamp, utcNow());
    if (mounted) inform(context, t.sf.backup_ready);
  }

  Future<void> restoreFile([DocumentInput? initial]) async {
    final file = initial ?? await widget.documents.open('backup');
    if (file == null || !mounted) return;
    final raw = file.bytes;
    if (ProtectedFile.supported(raw)) {
      final pass = await password(existing: true);
      if (pass == null || !mounted) return;
      final data = await whileBusy(
        context,
        t.sf.backup_unpack,
        () => BackupService.unlock(raw, pass),
      );
      if (mounted) await replace(data);
    } else {
      final data = await whileBusy(
        context,
        t.sf.backup_unpack,
        () => LegacyImport.supported(raw)
            ? LegacyImport.read(widget.db, raw)
            : readHistory(raw),
      );
      if (mounted) await replace(data, plain: true);
    }
  }

  Future<void> replace(HistoryData incoming, {bool plain = false}) async {
    if (incoming.schema != widget.db.schemaVersion) {
      throw const FormatException('history_version');
    }
    final before = await backup.history.snapshot(chats: incoming.chats);
    if (!mounted) return;
    Widget overview(BuildContext ctx, String title, HistoryData history) =>
        Panel(
          padding: const EdgeInsets.all(14),
          color: ctx.tones.surfaceContainerHigh,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: ctx.subhead),
              const SizedBox(height: 5),
              for (final e in {
                t.sf.accounts: history.accounts,
                t.sf.transactions: history.payments,
                t.sf.receipts: history.receipts,
                if (history.chats)
                  t.sf.conversations: history.tables['sf_threads']!.length,
              }.entries)
                Row(
                  children: [
                    Expanded(child: Text(e.key)),
                    Text('${e.value}', style: ctx.subhead),
                  ],
                ),
            ],
          ),
        );
    final ok = await sheet<bool>(
      context,
      (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(17, 0, 17, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.sf.backup_replace, style: ctx.heading),
            const SizedBox(height: 8),
            Text(t.sf.backup_replace_hint),
            if (plain)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  t.sf.backup_unencrypted,
                  style: TextStyle(color: ctx.tones.error),
                ),
              ),
            const SizedBox(height: 14),
            overview(ctx, t.sf.backup_current, before),
            const SizedBox(height: 10),
            overview(ctx, t.sf.backup_target, incoming),
            const SizedBox(height: 16),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: ctx.tones.error,
                foregroundColor: ctx.tones.onError,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(t.sf.backup_import),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t.sf.cancel),
            ),
          ],
        ),
      ),
    );
    if (!mounted || ok != true) return;
    await whileBusy(
      context,
      t.sf.backup_updating,
      () => backup.restore(incoming, expected: before.fingerprint),
    );
    if (!widget.db.inMemory) {
      await UserSettingService.instance.initializeGlobalStateMap();
      await AutoBackupService.instance.resetAfterRestore();
      appStateKey.currentState?.refreshAppState();
    }
    if (mounted) inform(context, t.sf.backup_replaced);
  }

  Future<void> undo() async {
    final previous = await whileBusy(
      context,
      t.sf.backup_unpack,
      backup.recovery.read,
    );
    if (mounted) await replace(previous);
  }

  Future<void> connect([String? key]) async {
    await whileBusy(context, t.sf.authorize, () => backup.connect(key: key));
  }

  Future<void> schedule(SfSyncData row, {bool change = false}) async {
    final enabled = row.enabled == 0 || change;
    int minutes = row.frequency;
    String? pass;
    if (enabled) {
      final choice = await choose<int>(
        context,
        t.sf.frequency,
        frequencyOptions,
        selected: minutes,
      );
      if (choice == null || !mounted) return;
      minutes = choice;
      pass = await password(remember: true);
      if (pass == null || !mounted) return;
    }
    await backup.automatic(
      row.id,
      enabled: enabled,
      password: pass,
      minutes: minutes,
    );
  }

  Future<void> upload(SfSyncData row) async {
    final pass = row.enabled == 0 ? await password() : null;
    if (!mounted || row.enabled == 0 && pass == null) return;
    await whileBusy(
      context,
      t.sf.backup_processing,
      () => backup.backup(row.id, password: pass),
    );
    if (mounted) inform(context, t.sf.backup_ready);
  }

  Future<void> versions(SfSyncData row) async {
    final list = await whileBusy(
      context,
      t.sf.backup_versions,
      () => backup.versions(row.id),
    );
    if (!mounted) return;
    if (list.isEmpty) {
      inform(context, t.sf.backup_empty);
      return;
    }
    final file = await choose<DriveVersion>(context, t.sf.backup_versions, {
      for (final v in list)
        v: '${dateLabel(v.created, time: true, year: true)} · ${(v.bytes / 1048576).toStringAsFixed(2).replaceAll('.', ',')} ${t.sf.backup_bytes}',
    });
    if (!mounted || file == null) return;
    final pass = await password(existing: true);
    if (pass == null || !mounted) return;
    final data = await whileBusy(context, t.sf.backup_unpack, () async {
      final bytes = await backup.fetch(row.id, file);
      return BackupService.unlock(bytes, pass);
    });
    if (mounted) await replace(data);
  }

  Future<void> manage(_DriveAccount a) async {
    final row = a.row;
    final choice = await choose<int>(context, a.email ?? t.sf.google_account, {
      0: t.sf.sign_again,
      if (row.enabled != 0) 1: t.sf.frequency,
      2: t.sf.disconnect,
      3: t.sf.revoke,
    });
    if (!mounted || choice == null) return;
    if (choice == 0) {
      await connect(row.id);
      return;
    }
    if (choice == 1) {
      await schedule(row, change: true);
      return;
    }
    await forgetGoogle(context, links, row.id, revoke: choice == 3);
  }

  Widget drive(BuildContext ctx, _DriveAccount a) {
    final row = a.row;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: CloudIdentity(
                    a.email,
                    syncLabel(row),
                    icon: Icons.cloud_done_outlined,
                  ),
                ),
                IconButton(
                  onPressed: () => run(() => manage(a)),
                  tooltip: t.sf.settings,
                  icon: const Icon(Icons.more_vert_rounded),
                ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(t.sf.backup_automatic),
              subtitle: Text(
                frequencyOptions[row.frequency] ?? t.sf.backup_daily,
              ),
              value: row.enabled != 0,
              onChanged: (_) => run(() => schedule(row)),
            ),
            FilledButton.tonalIcon(
              onPressed: () => run(() => upload(row)),
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(t.sf.backup_now),
            ),
            TextButton.icon(
              onPressed: () => run(() => versions(row)),
              icon: const Icon(Icons.history_rounded),
              label: Text(t.sf.backup_versions),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !working,
    child: PageFrame(
      t.sf.backups,
      body: AbsorbPointer(
        absorbing: working,
        child: FutureBuilder(
          future: data,
          builder: (ctx, snap) {
            if (snap.hasError) {
              return EmptyNotice(
                Icons.lock_outline_rounded,
                t.sf.attention,
                t.sf.backup_error,
                action: TextButton(onPressed: refresh, child: Text(t.sf.retry)),
              );
            }
            if (!snap.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final value = snap.requireData;
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
              children: [
                Panel(
                  color: Palette.navy,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.shield_outlined,
                        color: Palette.mint,
                        size: 32,
                      ),
                      const SizedBox(height: 15),
                      Text(
                        t.sf.backup_aes,
                        style: ctx.subhead.copyWith(color: Colors.white),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        t.sf.backup_info,
                        style: ctx.caption.copyWith(
                          color: const Color(0xffd6e0f6),
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                SectionTitle(t.sf.backup_local),
                const SizedBox(height: 8),
                Panel(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    children: [
                      SettingRow(
                        Icons.save_alt_rounded,
                        t.sf.backup_create,
                        () => run(local),
                        detail: value.stamp == null
                            ? t.sf.never
                            : dateLabel(value.stamp!, time: true),
                      ),
                      SettingRow(
                        Icons.restore_page_outlined,
                        t.sf.backup_restore,
                        () => run(restoreFile),
                        detail: t.sf.backup_restore_tip,
                      ),
                      if (value.recovery)
                        SettingRow(
                          Icons.restore_rounded,
                          t.sf.backup_previous,
                          () => run(undo),
                          detail: t.sf.backup_prior_hint,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                const SectionTitle('Google Drive'),
                const SizedBox(height: 7),
                Text(t.sf.backup_drive_help, style: ctx.caption),
                const SizedBox(height: 12),
                for (final item in value.drive) drive(ctx, item),
                OutlinedButton.icon(
                  onPressed: () => run(connect),
                  icon: const Icon(Icons.add_to_drive_outlined),
                  label: Text(
                    value.drive.isEmpty ? t.sf.backup_connect : t.sf.add_google,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class BackupPassword extends StatefulWidget {
  const BackupPassword({
    super.key,
    required this.existing,
    required this.remember,
  });
  final bool existing, remember;
  @override
  State<BackupPassword> createState() => _BackupPasswordState();
}

class _BackupPasswordState extends State<BackupPassword> {
  final first = TextEditingController(), second = TextEditingController();
  bool visible = false;
  String? error;
  @override
  void dispose() {
    first.dispose();
    second.dispose();
    super.dispose();
  }

  void apply() {
    if (!ProtectedFile.validPassword(first.text)) {
      setState(() => error = t.sf.backup_length);
      return;
    }
    if (!widget.existing && first.text != second.text) {
      setState(() => error = t.sf.backup_wrong);
      return;
    }
    Navigator.pop(context, first.text);
  }

  @override
  Widget build(BuildContext context) {
    Widget field(TextEditingController c, String label) => TextField(
      controller: c,
      obscureText: !visible,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      maxLength: 512,
      keyboardType: TextInputType.visiblePassword,
      decoration: fieldDecoration(context, label).copyWith(
        counterText: '',
        suffixIcon: c == first
            ? IconButton(
                tooltip: t.sf.backup_show,
                onPressed: () => setState(() => visible = !visible),
                icon: Icon(
                  visible
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
              )
            : null,
      ),
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(t.sf.backup_password, style: context.heading),
          const SizedBox(height: 12),
          if (!widget.existing) ...[
            Text(t.sf.backup_save_pass),
            const SizedBox(height: 8),
            if (widget.remember)
              Text(t.sf.backup_keep_pass, style: context.caption),
            Text(t.sf.backup_length, style: context.caption),
            const SizedBox(height: 16),
          ],
          field(first, t.sf.backup_password),
          const SizedBox(height: 12),
          if (!widget.existing) field(second, t.sf.backup_pass_repeat),
          if (error != null)
            Text(error!, style: TextStyle(color: context.tones.error)),
          const SizedBox(height: 12),
          FilledButton(onPressed: apply, child: Text(t.sf.proceed)),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(t.sf.cancel),
          ),
        ],
      ),
    );
  }
}
