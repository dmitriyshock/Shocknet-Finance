import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

export 'package:material_ui/material_ui.dart' hide Flow;
export 'package:monekin/core/database/app_db.dart';
export 'package:monekin/core/database/services/shocknight/analytics_service.dart';
export 'package:monekin/core/database/services/shocknight/queries.dart';
export 'package:monekin/core/models/imports/draft.dart';
export 'package:monekin/core/routes/route_utils.dart';
export 'package:monekin/i18n/generated/translations.g.dart';

abstract final class Palette {
  static const navy = Color(0xFF142444);
  static const mint = Color(0xFF66E3CC);
  static const sky = Color(0xFFB1C9FF);
  static const hues = [
    Color(0xFF3B8E81),
    Color(0xFF6764CC),
    Color(0xFFE88C54),
    Color(0xFF498BCA),
    Color(0xFFBD6BA4),
    Color(0xFF929C53),
    Color(0xFFB18558),
    Color(0xFF6683A2),
  ];
}

extension FinanceStyle on BuildContext {
  ColorScheme get tones => Theme.of(this).colorScheme;
  bool get night => Theme.of(this).brightness == Brightness.dark;
  Color get panelColor => night ? tones.surfaceContainerLow : Colors.white;
  Color get pageColor => night
      ? tones.surface
      : Color.alphaBlend(
          tones.primary.withValues(alpha: .022),
          const Color(0xfff8f9fc),
        );
  Color get muted => tones.onSurfaceVariant;
  Color get positive => night ? Palette.mint : const Color(0xFF16745F);
  TextStyle get heading => TextStyle(
    fontFamily: 'Jost',
    fontSize: 25,
    height: 1.16,
    fontWeight: FontWeight.w700,
    letterSpacing: -.6,
    color: tones.onSurface,
  );
  TextStyle get subhead => TextStyle(
    fontSize: 17,
    fontWeight: FontWeight.w700,
    height: 1.24,
    letterSpacing: -.2,
    color: tones.onSurface,
  );
  TextStyle get caption => TextStyle(
    fontSize: 13,
    height: 1.38,
    fontWeight: FontWeight.w500,
    color: muted,
  );
}

String dateLabel(DateTime date, {bool time = false, bool year = false}) {
  final now = DateTime.now();
  final d = date.toLocal();
  final same = dayOf(d);
  final day = same == dayOf(now)
      ? t.sf.today
      : same == DateTime(now.year, now.month, now.day - 1)
      ? t.sf.yesterday
      : DateFormat(
          year || d.year != now.year ? 'd MMMM y' : 'd MMMM',
          'ru',
        ).format(d);
  return time ? '$day · ${DateFormat.Hm('ru').format(d)}' : day;
}

String monthLabel(DateTime date, {bool year = false}) {
  final name = DateFormat(year ? 'LLLL y' : 'LLLL', 'ru').format(date);
  return name[0].toUpperCase() + name.substring(1);
}

String periodLabel(ReportWindow period) => switch (period.unit) {
  WindowUnit.day => dateLabel(period.start),
  WindowUnit.month => monthLabel(
    period.start,
    year: period.start.year != DateTime.now().year,
  ),
  WindowUnit.year => period.start.year.toString(),
  WindowUnit.all => t.sf.any_time,
  _ =>
    '${DateFormat('dd.MM.yy').format(period.start)} – ${DateFormat('dd.MM.yy').format(period.through)}',
};

String flowTitle(FlowKind kind) => switch (kind) {
  FlowKind.expense => t.sf.expense,
  FlowKind.income => t.sf.income,
  FlowKind.transfer => t.sf.transfer,
  FlowKind.refund => t.sf.refund,
};

String sourceTitle(String source) => switch (source) {
  'qr' => t.sf.qr,
  'bank' => t.sf.bank,
  'voice' => t.sf.voice,
  'camera' => t.sf.camera,
  'file' => t.sf.import_file,
  'shared' => t.sf.shared,
  'gmail' => 'Gmail',
  'structured' => t.sf.structured,
  'assistant' => t.sf.assistant,
  _ => t.sf.manual,
};

void inform(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
}

String reasonFor(Object error) {
  final code = error is FormatException ? error.message : '';
  return switch (code) {
    'account' || 'account_date' => t.sf.select_account,
    'refund_excess' => t.sf.refund_max,
    'has_refunds' => t.sf.has_refunds,
    'transfer' => t.sf.different_accounts,
    'payments' => t.sf.split_error,
    'split' => t.sf.split_locked,
    'linked' => t.sf.fixed_amount,
    'changed' => t.sf.changed,
    'link' || 'conflicting_ids' => t.sf.conflict,
    _ => error is FormatException ? t.sf.invalid : t.sf.error,
  };
}

Future<bool> confirmAction(
  BuildContext context,
  String title,
  String message, {
  String? action,
  bool danger = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t.sf.cancel),
          ),
          FilledButton(
            style: danger
                ? FilledButton.styleFrom(
                    backgroundColor: ctx.tones.error,
                    foregroundColor: ctx.tones.onError,
                  )
                : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action ?? t.sf.confirm),
          ),
        ],
      ),
    ) ??
    false;

Future<T?> sheet<T>(
  BuildContext context,
  WidgetBuilder builder, {
  bool dismissible = true,
}) => showModalBottomSheet<T>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  showDragHandle: true,
  isDismissible: dismissible,
  enableDrag: dismissible,
  constraints: const BoxConstraints(maxWidth: 620),
  backgroundColor: context.panelColor,
  builder: (ctx) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
    child: SafeArea(top: false, child: builder(ctx)),
  ),
);

Future<T?> choose<T>(
  BuildContext context,
  String title,
  Map<T, String> values, {
  T? selected,
}) {
  var query = '';
  return sheet<T>(
    context,
    (ctx) => StatefulBuilder(
      builder: (ctx, update) {
        final matches = values.entries
            .where(
              (e) =>
                  query.isEmpty ||
                  e.value.toLowerCase().replaceAll('ё', 'е').contains(query),
            )
            .toList();
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * .74,
          ),
          child: ListView(
            shrinkWrap: true,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 14),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                child: Text(title, style: ctx.heading),
              ),
              if (values.length > 12)
                Padding(
                  padding: const EdgeInsets.fromLTRB(5, 0, 5, 8),
                  child: TextField(
                    key: const ValueKey('selection-query'),
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: ctx.pageColor,
                      prefixIcon: const Icon(Icons.search_rounded),
                      hintText: t.sf.search,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onChanged: (v) => update(
                      () => query = v.trim().toLowerCase().replaceAll('ё', 'е'),
                    ),
                  ),
                ),
              if (matches.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(t.sf.nothing_found),
                ),
              for (final e in matches)
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  title: Text(e.value),
                  selected: selected == e.key,
                  selectedTileColor: ctx.tones.primaryContainer.withValues(
                    alpha: .42,
                  ),
                  trailing: selected == e.key
                      ? Icon(Icons.check_rounded, color: ctx.tones.primary)
                      : null,
                  onTap: () => Navigator.pop(ctx, e.key),
                ),
            ],
          ),
        );
      },
    ),
  );
}

Future<ReportWindow?> choosePeriod(
  BuildContext context,
  ReportWindow current,
) async {
  final unit = await choose<WindowUnit>(context, t.sf.period, {
    WindowUnit.day: t.sf.day,
    WindowUnit.week: t.sf.week,
    WindowUnit.month: t.sf.month,
    WindowUnit.year: t.sf.year,
    WindowUnit.range: t.sf.custom,
    WindowUnit.all: t.sf.any_time,
  }, selected: current.unit);
  if (unit == null || !context.mounted) return null;
  if (unit != WindowUnit.range) {
    return ReportWindow.forDate(DateTime.now(), unit);
  }
  final dates = await showDateRangePicker(
    context: context,
    firstDate: DateTime(1900),
    lastDate: DateTime(2100, 12, 31),
    initialDateRange: current.unit == WindowUnit.all
        ? null
        : DateTimeRange(start: current.start, end: current.through),
  );
  return dates == null ? null : ReportWindow.range(dates.start, dates.end);
}

class PeriodControl extends StatelessWidget {
  const PeriodControl(this.value, this.changed, {super.key});
  final ReportWindow value;
  final ValueChanged<ReportWindow> changed;
  @override
  Widget build(BuildContext context) {
    final all = value.unit == WindowUnit.all;
    final next = value.shift(1);
    final prev = value.shift(-1);
    return Row(
      children: [
        IconButton(
          tooltip: t.sf.previous,
          onPressed: all || prev.start.year < 1900 ? null : () => changed(prev),
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Expanded(
          child: TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: context.tones.onSurface,
            ),
            onPressed: () async {
              final p = await choosePeriod(context, value);
              if (p != null && context.mounted) changed(p);
            },
            icon: const Icon(Icons.calendar_today_outlined, size: 17),
            label: Text(
              periodLabel(value),
              textAlign: TextAlign.center,
              maxLines: 2,
            ),
          ),
        ),
        IconButton(
          tooltip: t.sf.next,
          onPressed: all || next.end.isAfter(DateTime(2101))
              ? null
              : () => changed(next),
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }
}

class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.onTap,
    this.color,
    this.radius = 22,
  });
  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? color;
  final double radius;
  @override
  Widget build(BuildContext context) {
    final border = BorderRadius.circular(radius);
    final body = Padding(padding: padding, child: child);
    return Material(
      color: color ?? context.panelColor,
      borderRadius: border,
      clipBehavior: Clip.antiAlias,
      child: onTap == null ? body : InkWell(onTap: onTap, child: body),
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(
    this.label, {
    super.key,
    this.action,
    this.onTap,
    this.trailing,
  });
  final String label;
  final String? action;
  final VoidCallback? onTap;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(label, style: context.subhead)),
      ?trailing,
      if (onTap != null)
        TextButton(onPressed: onTap, child: Text(action ?? t.sf.show_all)),
    ],
  );
}

class Amount extends StatelessWidget {
  const Amount(
    this.minor, {
    super.key,
    this.style,
    this.prefix = '',
    this.align = Alignment.centerLeft,
    this.trim = true,
  });
  final int minor;
  final TextStyle? style;
  final String prefix;
  final Alignment align;
  final bool trim;
  @override
  Widget build(BuildContext context) => StreamBuilder<bool>(
    stream: PrivateModeService.instance.privateModeStream,
    initialData: PrivateModeService.instance.hidden,
    builder: (ctx, snapshot) {
      final value = snapshot.data == true
          ? '•••••'
          : '$prefix${MinorUnits.rub(minor, trim: trim)}';
      return FittedBox(
        fit: BoxFit.scaleDown,
        alignment: align,
        child: Text(
          value.replaceAll('\u202f', '\u00a0'),
          maxLines: 1,
          style: (style ?? ctx.subhead).copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      );
    },
  );
}

class EmptyNotice extends StatelessWidget {
  const EmptyNotice(
    this.icon,
    this.title,
    this.message, {
    super.key,
    this.action,
  });
  final IconData icon;
  final String title, message;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconBubble(icon, size: 54),
        const SizedBox(height: 14),
        Text(title, textAlign: TextAlign.center, style: context.subhead),
        const SizedBox(height: 5),
        Text(message, textAlign: TextAlign.center, style: context.caption),
        if (action != null) ...[const SizedBox(height: 18), action!],
      ],
    ),
  );
}

class IconBubble extends StatelessWidget {
  const IconBubble(
    this.icon, {
    super.key,
    this.color,
    this.size = 42,
    this.solid = false,
  });
  final IconData icon;
  final Color? color;
  final double size;
  final bool solid;
  @override
  Widget build(BuildContext context) {
    final c = color ?? context.tones.primary;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * .34),
        color: solid ? c : c.withValues(alpha: context.night ? .225 : .105),
      ),
      child: Icon(icon, color: solid ? Colors.white : c, size: size * .53),
    );
  }
}

Color categoryColor(CategoryInfo? category) {
  final code = category?.color.replaceAll('#', '');
  return code == null
      ? Palette.hues.last
      : Color(int.tryParse('FF$code', radix: 16) ?? 0xff7183a3);
}

IconData categoryIcon(String? id) => switch (id) {
  '1_4' => Icons.content_cut_rounded,
  '1_3' => Icons.fitness_center_rounded,
  '2_1' || '2_10' => Icons.restaurant_rounded,
  '2_4' => Icons.set_meal_rounded,
  '2_8' => Icons.local_cafe_rounded,
  '2_9' => Icons.cake_outlined,
  '3_2' => Icons.devices_rounded,
  '3_3' => Icons.checkroom_rounded,
  '4_5' => Icons.subscriptions_outlined,
  '5_2' => Icons.local_gas_station_rounded,
  '5_7' => Icons.local_taxi_outlined,
  '5_1' => Icons.directions_transit_rounded,
  '6_6' => Icons.cleaning_services_outlined,
  _ => switch (id?.split('_').first) {
    '1' => Icons.favorite_border_rounded,
    '2' => Icons.shopping_basket_outlined,
    '3' => Icons.shopping_bag_outlined,
    '4' => Icons.local_activity_outlined,
    '5' => Icons.directions_car_filled_outlined,
    '6' => Icons.home_outlined,
    '7' => Icons.request_quote_outlined,
    '8' => Icons.pets_rounded,
    '9' => Icons.flight_takeoff_rounded,
    '10' => Icons.work_outline_rounded,
    '11' => Icons.redeem_rounded,
    '13' => Icons.show_chart_rounded,
    '19' => Icons.people_alt_outlined,
    _ => Icons.category_outlined,
  },
};

class MovementTile extends StatelessWidget {
  const MovementTile(
    this.entry,
    this.categories, {
    super.key,
    required this.onTap,
    this.showDate = true,
  });
  final Movement entry;
  final Map<String, CategoryInfo> categories;
  final VoidCallback onTap;
  final bool showDate;
  @override
  Widget build(BuildContext context) {
    final category = categories[entry.categoryId];
    final kind = entry.kind;
    final positive = kind == FlowKind.income || kind == FlowKind.refund;
    final label = kind == FlowKind.transfer || kind == FlowKind.refund
        ? flowTitle(kind)
        : category?.name ?? entry.account;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
        child: Row(
          children: [
            IconBubble(switch (kind) {
              FlowKind.transfer => Icons.swap_horiz_rounded,
              FlowKind.refund => Icons.undo_rounded,
              _ => categoryIcon(entry.categoryId),
            }, color: positive ? context.positive : categoryColor(category)),
            const SizedBox(width: 12),
            Expanded(
              flex: 5,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.subhead.copyWith(fontSize: 15),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    showDate
                        ? '$label · ${dateLabel(entry.date)}'
                        : '$label · ${entry.account}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.caption.copyWith(fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              flex: 3,
              child: Align(
                alignment: Alignment.centerRight,
                child: Amount(
                  entry.amount,
                  prefix: positive ? '+' : '',
                  align: Alignment.centerRight,
                  style: context.subhead.copyWith(
                    fontSize: 15,
                    color: positive ? context.positive : null,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SettingRow extends StatelessWidget {
  const SettingRow(
    this.icon,
    this.label,
    this.onTap, {
    super.key,
    this.detail,
    this.trailing,
    this.color,
  });
  final IconData icon;
  final String label;
  final String? detail;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Color? color;
  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
    leading: IconBubble(icon, color: color, size: 38),
    title: Text(
      label,
      style: context.subhead.copyWith(fontSize: 15, color: color),
    ),
    subtitle: detail == null ? null : Text(detail!, style: context.caption),
    trailing:
        trailing ??
        (onTap != null
            ? Icon(Icons.chevron_right_rounded, color: context.muted)
            : null),
    onTap: onTap,
  );
}

class PageFrame extends StatelessWidget {
  const PageFrame(
    this.title, {
    super.key,
    required this.body,
    this.actions = const [],
    this.bottom,
    this.floatingActionButton,
  });
  final String title;
  final Widget body;
  final List<Widget> actions;
  final Widget? bottom, floatingActionButton;
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: context.pageColor,
    appBar: AppBar(
      backgroundColor: context.pageColor,
      surfaceTintColor: Colors.transparent,
      title: Text(title, style: context.heading.copyWith(fontSize: 21)),
      centerTitle: false,
      actions: actions,
    ),
    body: SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: body,
        ),
      ),
    ),
    floatingActionButton: floatingActionButton,
    bottomNavigationBar: bottom == null
        ? null
        : SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(18, 8, 18, 14),
            child: bottom!,
          ),
  );
}
