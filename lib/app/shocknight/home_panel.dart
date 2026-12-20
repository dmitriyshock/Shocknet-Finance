import 'dart:math' as math;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:monekin/app/accounts/all_accounts_page.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';

import 'charts.dart';
import 'components.dart';
import 'entry_editor.dart';
import 'payment_page.dart';

class HomePanel extends StatelessWidget {
  const HomePanel(
    this.db,
    this.report, {
    super.key,
    required this.tab,
    required this.openMenu,
    required this.voice,
    required this.receipt,
    required this.gmail,
    required this.backup,
    required this.gmailState,
    required this.backupState,
  });
  final AppDB db;
  final FinanceReport report;
  final ValueChanged<int> tab;
  final VoidCallback openMenu, voice, receipt, gmail, backup;
  final String gmailState, backupState;

  @override
  Widget build(BuildContext context) {
    final newUser =
        report.accounts.every((a) => a.minor == 0) && report.entries.isEmpty;
    final now = DateTime.now();
    final list = report.entries.take(5);
    return ListView(
      key: const PageStorageKey('home'),
      padding: const EdgeInsets.fromLTRB(17, 8, 17, 28),
      children: [
        Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(13),
              child: ColoredBox(
                color: Palette.navy,
                child: SvgPicture.asset(
                  'assets/resources/mark.svg',
                  width: 39,
                  height: 39,
                  excludeFromSemantics: true,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text.rich(
                  TextSpan(
                    text: 'Shocknight',
                    style: context.heading.copyWith(
                      fontSize: 21.5,
                      letterSpacing: -.65,
                    ),
                    children: [
                      TextSpan(
                        text: ' Finance',
                        style: TextStyle(
                          fontWeight: FontWeight.w500,
                          color: context.muted,
                          letterSpacing: -.55,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            IconButton.filledTonal(
              tooltip: t.sf.settings,
              onPressed: openMenu,
              style: IconButton.styleFrom(
                backgroundColor: context.panelColor,
                foregroundColor: context.tones.onSurface,
              ),
              icon: const Icon(Icons.tune_rounded, size: 22),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _BalanceCard(report),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final entry in <(IconData, String, VoidCallback)>[
              (
                Icons.add_rounded,
                t.sf.expense,
                () => enterPayment(context, db),
              ),
              (Icons.mic_none_rounded, t.sf.voice, voice),
              (Icons.qr_code_scanner_rounded, t.sf.receipt, receipt),
              (Icons.auto_awesome_outlined, t.sf.chat, () => tab(4)),
            ])
              Expanded(
                child: _QuickAction(
                  entry.$1,
                  entry.$2,
                  entry.$3,
                  selected: entry.$1 == Icons.add_rounded,
                ),
              ),
          ],
        ),
        const SizedBox(height: 20),
        if (newUser) ...[
          Panel(
            onTap: () => openingBalances(context, db, report.accounts),
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: SettingRow(
              Icons.account_balance_wallet_outlined,
              t.sf.open_balance,
              () => openingBalances(context, db, report.accounts),
              detail: t.sf.start_hint,
            ),
          ),
          const SizedBox(height: 14),
        ],
        SpendingPanel(
          report,
          compact: true,
          onCategory: (s) {
            final entries = report.entries
                .where(
                  (e) =>
                      e.spending &&
                      e.matchesCategory(s.category!, report.categories),
                )
                .toList();
            RouteUtils.pushRoute(
              MovementsPage(db, s.label, entries, report.categories),
            );
          },
          onAll: () => tab(3),
        ),
        const SizedBox(height: 10),
        SectionTitle(t.sf.recent, onTap: () => tab(1)),
        Panel(
          padding: EdgeInsets.zero,
          child: list.isEmpty
              ? EmptyNotice(
                  Icons.receipt_long_outlined,
                  t.sf.no_transactions,
                  t.sf.add_first,
                  action: OutlinedButton(
                    onPressed: () => enterPayment(context, db),
                    child: Text(t.sf.new_entry),
                  ),
                )
              : Column(
                  children: [
                    for (final e in list)
                      MovementTile(
                        e,
                        report.categories,
                        onTap: () => showPayment(db, e.id),
                        showDate: dayOf(e.date) != dayOf(now),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 22),
        Text(t.sf.synchronization, style: context.subhead),
        const SizedBox(height: 10),
        Panel(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              SettingRow(
                Icons.mail_outline_rounded,
                'Gmail',
                gmail,
                detail: gmailState,
              ),
              SettingRow(
                Icons.cloud_done_outlined,
                t.sf.backup,
                backup,
                detail: backupState,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _QuickAction extends StatelessWidget {
  const _QuickAction(
    this.icon,
    this.label,
    this.onTap, {
    this.selected = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
        child: Column(
          children: [
            Container(
              width: 52,
              height: 52,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? Palette.mint : context.panelColor,
                borderRadius: BorderRadius.circular(18),
                border: selected
                    ? null
                    : Border.all(
                        width: .7,
                        color: context.tones.outlineVariant.withValues(
                          alpha: .28,
                        ),
                      ),
              ),
              child: Icon(
                icon,
                color: selected ? Palette.navy : context.tones.onSurface,
                size: selected ? 27 : 23,
              ),
            ),
            const SizedBox(height: 7),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: context.tones.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> openingBalances(
  BuildContext context,
  AppDB db,
  List<Balance> accounts,
) async {
  if (accounts.isEmpty) {
    await RouteUtils.pushRoute(const AllAccountsPage());
    return;
  }
  final result = await sheet<Map<String, int>>(
    context,
    (ctx) => _OpeningEditor(accounts),
  );
  if (result == null) return;
  try {
    await db.transaction(() async {
      for (final account in accounts) {
        final n = await db.writeSql(
          db.accounts,
          'UPDATE accounts SET iniValueMinor=? WHERE id=? AND currencyId=? AND iniValueMinor=? AND iniValueScale=100',
          [result[account.id], account.id, 'RUB', account.opening],
        );
        if (n != 1) throw const FormatException('changed');
      }
    });
    if (context.mounted) inform(context, t.sf.saved);
  } catch (e) {
    if (context.mounted) inform(context, reasonFor(e));
  }
}

class _OpeningEditor extends StatefulWidget {
  const _OpeningEditor(this.accounts);
  final List<Balance> accounts;
  @override
  State<_OpeningEditor> createState() => _OpeningEditorState();
}

class _OpeningEditorState extends State<_OpeningEditor> {
  late final fields = {
    for (final a in widget.accounts)
      a.id: TextEditingController(
        text: a.opening == 0 ? '' : rawAmount(a.opening),
      ),
  };
  String? error;
  @override
  void dispose() {
    for (final f in fields.values) {
      f.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 14,
      children: [
        Text(t.sf.opening, style: context.heading),
        Text(t.sf.start_hint, style: context.caption),
        for (final a in widget.accounts)
          NumberBox(fields[a.id]!, a.name, signed: true),
        if (error != null)
          Text(error!, style: TextStyle(color: context.tones.error)),
        FilledButton(
          onPressed: () {
            try {
              Navigator.pop(context, {
                for (final e in fields.entries)
                  e.key: e.value.text.trim().isEmpty
                      ? 0
                      : MinorUnits.parse(e.value.text),
              });
            } catch (e) {
              setState(() => error = reasonFor(e));
            }
          },
          child: Text(t.sf.save),
        ),
      ],
    ),
  );
}

class _BalanceCard extends StatelessWidget {
  const _BalanceCard(this.report);
  final FinanceReport report;
  @override
  Widget build(BuildContext context) {
    final privacy = PrivateModeService.instance;
    const caption = TextStyle(
      color: Color(0xFFCCD8EE),
      fontSize: 13.5,
      fontWeight: FontWeight.w500,
    );
    Widget total(String label, int minor, bool plus) => Expanded(
      child: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: (plus ? Palette.mint : Palette.sky).withValues(alpha: .13),
              shape: BoxShape.circle,
            ),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(
                plus ? Icons.south_west_rounded : Icons.north_east_rounded,
                size: 16,
                color: plus ? Palette.mint : Palette.sky,
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: caption.copyWith(fontSize: 12)),
                const SizedBox(height: 1),
                Amount(
                  minor,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    fontSize: 16,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(27),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF192F53), Color(0xFF101D39)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: CustomPaint(
          painter: const _OrbitPainter(),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 13, 16, 19),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Flexible(
                      flex: 4,
                      child: Text(t.sf.balance, style: caption),
                    ),
                    StreamBuilder<bool>(
                      stream: privacy.privateModeStream,
                      initialData: privacy.hidden,
                      builder: (ctx, snap) {
                        final hidden = snap.data ?? false;
                        return IconButton(
                          tooltip: hidden ? t.sf.private_off : t.sf.private_on,
                          color: caption.color,
                          iconSize: 18,
                          visualDensity: VisualDensity.compact,
                          onPressed: () => privacy.setPrivateMode(!hidden),
                          icon: Icon(
                            hidden
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                          ),
                        );
                      },
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () =>
                          RouteUtils.pushRoute(const AllAccountsPage()),
                      tooltip: t.sf.accounts,
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.white.withValues(alpha: .09),
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                      ),
                      icon: const Icon(
                        Icons.account_balance_wallet_outlined,
                        size: 19,
                      ),
                    ),
                  ],
                ),
                InkWell(
                  onTap: () => RouteUtils.pushRoute(const AllAccountsPage()),
                  child: Amount(
                    report.balance,
                    style: const TextStyle(
                      fontFamily: 'Jost',
                      fontWeight: FontWeight.w600,
                      fontSize: 38,
                      color: Colors.white,
                      height: 1.16,
                      letterSpacing: -.9,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '${t.sf.money_accounts} · ${monthLabel(report.window.start, year: true)}',
                  style: caption.copyWith(
                    fontSize: 12,
                    color: const Color(0xffafbfdb),
                  ),
                ),
                const SizedBox(height: 19),
                Divider(color: Colors.white.withValues(alpha: .12), height: 1),
                const SizedBox(height: 14),
                Row(
                  children: [
                    total(t.sf.incomes, report.income, true),
                    Container(
                      color: Colors.white.withValues(alpha: .14),
                      height: 33,
                      width: 1,
                      margin: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    total(t.sf.expenses, report.expense, false),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Decorative orbital lines, deliberately separate from financial graphs.
class _OrbitPainter extends CustomPainter {
  const _OrbitPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * .96, size.height * .17);
    final glow = Paint()
      ..shader = RadialGradient(
        colors: [
          Palette.mint.withValues(alpha: .135),
          Palette.sky.withValues(alpha: 0),
        ],
      ).createShader(Rect.fromCircle(center: center, radius: 180));
    canvas.drawRect(Offset.zero & size, glow);
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(-math.pi * .22);
    for (int i = 0; i < 7; i++) {
      final oval = Rect.fromCenter(
        center: Offset(i * 4.0, 0),
        width: 208.0 + i * 8,
        height: 92.0 + i * 12,
      );
      canvas.drawOval(
        oval,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .85
          ..color = Palette.sky.withValues(alpha: .12 - i * .011),
      );
    }
    canvas.restore();
    for (final (x, y, r) in [
      (.72, .18, 2.1),
      (.89, .38, 1.8),
      (.74, .53, 1.4),
    ]) {
      canvas.drawCircle(
        Offset(size.width * x, size.height * y),
        r,
        Paint()..color = Palette.mint.withValues(alpha: .58),
      );
    }
  }

  @override
  bool shouldRepaint(_OrbitPainter old) => false;
}
