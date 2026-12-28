import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/gmail_sync.dart';
import 'package:monekin/core/services/shocknight/gmail_api.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';

import 'cloud_ui.dart';
import 'components.dart';
import 'entry_editor.dart';

typedef MailSettings = ({
  String account,
  MailFilter filter,
  bool automatic,
  int minutes,
});
String mailResult(MailProgress p) =>
    t.sf.import_results(n: p.imported, check: p.review, skip: p.skipped);

class GmailPage extends StatefulWidget {
  const GmailPage(this.db, {super.key, this.sync});
  final AppDB db;
  final GmailSync? sync;
  @override
  State<GmailPage> createState() => _GmailPageState();
}

enum _MailActivity { authorize, checking, stopping }

class _GmailPageState extends State<GmailPage> {
  late final service = widget.sync ?? GmailSync(CloudLinks(widget.db));
  late final links = service.links;
  late Future<List<(SfSyncData, String?)>> accounts = _list();
  _MailActivity? busy;
  MailProgress? progress;
  bool get stopping => busy == _MailActivity.stopping;
  @override
  void dispose() {
    if (widget.sync == null) service.close();
    super.dispose();
  }

  Future<List<(SfSyncData, String?)>> _list() async {
    final items = await links.accounts(GoogleService.gmail);
    return [for (final row in items) (row, await links.email(row.id))];
  }

  void refresh() {
    if (mounted) {
      setState(() {
        accounts = _list();
        busy = null;
        progress = null;
      });
    }
  }

  Future<void> check(String key) async {
    if (!mounted) return;
    setState(() {
      busy = _MailActivity.checking;
      progress = null;
    });
    try {
      final result = await service.refresh(
        key,
        interactive: true,
        shouldStop: () => !mounted || stopping,
        onProgress: (p) {
          if (mounted) setState(() => progress = p);
        },
      );
      if (mounted) {
        inform(
          context,
          [
            mailResult(result),
            if (result.more) stopping ? t.sf.mail_paused : t.sf.keep_importing,
          ].join('\n'),
        );
      }
    } catch (e) {
      if (mounted) cloudError(context, e);
    } finally {
      refresh();
    }
  }

  Future<void> configure([SfSyncData? row]) async {
    final list = await widget.db.rows(
      "SELECT id,name FROM accounts WHERE type='money' AND currencyId='RUB' AND isSaving=0 AND closingDate IS NULL ORDER BY displayOrder,name",
    );
    final options = {
      for (final a in list) a.read<String>('id'): a.read<String>('name'),
    };
    if (!mounted) return;
    if (options.isEmpty) {
      inform(context, t.sf.select_account);
      return;
    }
    final form = await sheet<MailSettings>(
      context,
      (ctx) => MailForm(options, initial: row),
    );
    if (form == null || !mounted) return;
    setState(() => busy = _MailActivity.authorize);
    try {
      final key = await service.configure(
        key: row?.id,
        account: form.account,
        filter: form.filter,
        automatic: form.automatic,
        minutes: form.minutes,
      );
      if (mounted) await check(key);
    } catch (e) {
      if (mounted) cloudError(context, e);
      refresh();
    }
  }

  Future<void> menu(SfSyncData row) async {
    final action = await choose<int>(context, t.sf.actions, {
      0: t.sf.configure,
      if (row.enabled == 1 || row.accountId != null)
        3: row.enabled == 1 ? t.sf.mail_stop_auto : t.sf.mail_start_auto,
      1: t.sf.disconnect,
      2: t.sf.revoke,
    });
    if (!mounted || action == null) return;
    if (action == 0) {
      await configure(row);
      return;
    }
    if (action == 3) {
      final enable = row.enabled == 0;
      try {
        await service.setAutomatic(row.id, enabled: enable);
        if (mounted) {
          inform(context, enable ? t.sf.mail_auto_on : t.sf.mail_manual_on);
        }
      } catch (e) {
        if (mounted) cloudError(context, e);
      } finally {
        refresh();
      }
      return;
    }
    if (await forgetGoogle(context, links, row.id, revoke: action == 2)) {
      refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = switch (busy) {
      _MailActivity.authorize => t.sf.authorize,
      _MailActivity.checking => t.sf.checking,
      _MailActivity.stopping => t.sf.mail_stopping,
      null => null,
    };
    return PageFrame(
      t.sf.gmail_import,
      body: status != null
          ? BusyBody(
              status,
              detail: progress == null ? null : mailResult(progress!),
              onStop: busy == _MailActivity.checking
                  ? () => setState(() => busy = _MailActivity.stopping)
                  : null,
            )
          : FutureBuilder(
              future: accounts,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return EmptyNotice(
                    Icons.error_outline,
                    t.sf.error,
                    t.sf.permission_needed,
                  );
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final rows = snapshot.requireData;
                return ListView(
                  padding: const EdgeInsets.all(18),
                  children: [
                    Panel(
                      color: Palette.navy,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.mark_email_read_outlined,
                            size: 32,
                            color: Palette.mint,
                          ),
                          const SizedBox(height: 18),
                          Text(
                            t.sf.local_only,
                            style: context.subhead.copyWith(
                              color: Colors.white,
                              fontSize: 21,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            t.sf.gmail_help,
                            style: context.caption.copyWith(
                              color: const Color(0xffd0dbf1),
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    for (final (row, email) in rows) ...[
                      Panel(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: CloudIdentity(
                                    email,
                                    row.enabled == 0
                                        ? t.sf.manual
                                        : t.sf.minutes(n: row.frequency),
                                  ),
                                ),
                                IconButton(
                                  tooltip: t.sf.actions,
                                  onPressed: () => menu(row),
                                  icon: const Icon(Icons.more_vert_rounded),
                                ),
                              ],
                            ),
                            const Divider(height: 28),
                            Text(
                              row.nextPage == null && row.lastError == null
                                  ? t.sf.last_success
                                  : t.sf.mail_status,
                              style: context.caption,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              syncLabel(row),
                              style: TextStyle(
                                color: row.lastError == null
                                    ? null
                                    : context.tones.error,
                              ),
                            ),
                            const SizedBox(height: 15),
                            FilledButton.tonalIcon(
                              onPressed: () => check(row.id),
                              icon: const Icon(Icons.sync_rounded),
                              label: Text(
                                row.nextPage == null
                                    ? t.sf.refresh
                                    : t.sf.continue_sync,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],
                    FilledButton.icon(
                      onPressed: () => configure(),
                      icon: const Icon(Icons.add_rounded),
                      label: Text(
                        rows.isEmpty ? t.sf.connect_gmail : t.sf.add_google,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      t.sf.google_use,
                      textAlign: TextAlign.center,
                      style: context.caption,
                    ),
                  ],
                );
              },
            ),
    );
  }
}

class MailForm extends StatefulWidget {
  const MailForm(this.accounts, {super.key, this.initial});
  final Map<String, String> accounts;
  final SfSyncData? initial;
  @override
  State<MailForm> createState() => _MailFormState();
}

class _MailFormState extends State<MailForm> {
  late final senders = TextEditingController(text: widget.initial?.senders);
  late String account = widget.accounts.containsKey(widget.initial?.accountId)
      ? widget.initial!.accountId!
      : widget.accounts.keys.first;
  late int frequency = widget.initial?.frequency ?? 30;
  late bool automatic = widget.initial == null || widget.initial?.enabled == 1;
  late MailFilter range = widget.initial == null
      ? period(30)
      : GmailSync.filterFor(widget.initial!);
  String? error;
  static MailFilter period(int days) {
    final now = DateTime.now();
    return MailFilter(
      since: days == 0
          ? null
          : DateTime(now.year, now.month, now.day - days + 1),
    );
  }

  String get label {
    final since = range.since, until = range.until;
    if (since == null) return t.sf.all_mail;
    if (until == null) {
      final now = DateTime.now();
      final days =
          DateTime.utc(now.year, now.month, now.day)
              .difference(DateTime.utc(since.year, since.month, since.day))
              .inDays +
          1;
      return t.sf.last_days(n: days);
    }
    return '${dateLabel(since, year: true)} – ${dateLabel(until.subtract(const Duration(seconds: 1)), year: true)}';
  }

  @override
  void dispose() {
    senders.dispose();
    super.dispose();
  }

  Future<void> dates() async {
    final choice = await choose<int>(context, t.sf.sync_period, {
      for (final n in [7, 30, 90, 365]) n: t.sf.last_days(n: n),
      0: t.sf.all_mail,
      -1: t.sf.fixed_period,
    });
    if (!mounted || choice == null) return;
    if (choice >= 0) {
      setState(() => range = period(choice));
      return;
    }
    final result = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (!mounted || result == null) return;
    final d = result.end;
    setState(
      () => range = MailFilter(
        since: result.start,
        until: DateTime(d.year, d.month, d.day + 1),
      ),
    );
  }

  void submit() {
    try {
      final filter = MailFilter(
        since: range.since,
        until: range.until,
        senders: senders.text.split(RegExp(r'[,;\s]+')),
      );
      Navigator.pop(context, (
        account: account,
        filter: filter,
        automatic: automatic,
        minutes: frequency,
      ));
    } on FormatException {
      setState(() => error = t.sf.sender_hint);
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(19, 0, 19, 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.sf.gmail_import, style: context.heading),
        const SizedBox(height: 8),
        Text(t.sf.gmail_help, style: context.caption),
        const SizedBox(height: 12),
        SettingRow(
          Icons.account_balance_wallet_outlined,
          t.sf.account,
          () async {
            final value = await choose<String>(
              context,
              t.sf.account,
              widget.accounts,
              selected: account,
            );
            if (mounted && value != null) setState(() => account = value);
          },
          detail: widget.accounts[account],
        ),
        SettingRow(
          Icons.calendar_month_outlined,
          t.sf.sync_period,
          dates,
          detail: label,
        ),
        const SizedBox(height: 12),
        TextField(
          controller: senders,
          minLines: 1,
          maxLines: 4,
          maxLength: 1500,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.multiline,
          decoration: fieldDecoration(
            context,
            t.sf.senders,
            icon: Icons.alternate_email,
          ).copyWith(counterText: '', errorText: error, errorMaxLines: 5),
        ),
        const SizedBox(height: 6),
        Text(t.sf.sender_hint, style: context.caption),
        SwitchListTile.adaptive(
          value: automatic,
          onChanged: (v) => setState(() => automatic = v),
          title: Text(t.sf.automatic, style: context.subhead),
          subtitle: Text(t.sf.automatic_hint, style: context.caption),
          contentPadding: EdgeInsets.zero,
        ),
        if (automatic)
          SettingRow(Icons.timer_outlined, t.sf.frequency, () async {
            final value = await choose<int>(context, t.sf.frequency, {
              for (final n in [15, 30, 60, 180, 360, 720, 1440])
                n: n < 60 ? t.sf.minutes(n: n) : t.sf.hours(n: n ~/ 60),
            }, selected: frequency);
            if (mounted && value != null) setState(() => frequency = value);
          }, detail: t.sf.minutes(n: frequency)),
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: submit,
          icon: const Icon(Icons.sync_rounded),
          label: Text(widget.initial == null ? t.sf.connect_gmail : t.sf.apply),
        ),
      ],
    ),
  );
}
