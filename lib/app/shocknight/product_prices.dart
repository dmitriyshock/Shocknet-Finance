import 'package:intl/intl.dart';

import 'charts.dart';
import 'components.dart';

/// Each group has a common unit and dates run from oldest to newest.
class ProductPrices extends StatefulWidget {
  const ProductPrices(this.groups, {super.key, required this.onOpen});
  final Map<String?, List<ProductPrice>> groups;
  final ValueChanged<String> onOpen;

  @override
  State<ProductPrices> createState() => _ProductPricesState();
}

class _ProductPricesState extends State<ProductPrices> {
  int group = 0;
  int? cursor;

  @override
  void didUpdateWidget(ProductPrices oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.groups != oldWidget.groups) {
      group = 0;
      cursor = null;
    }
  }

  String unitLabel(String? name) => switch (name) {
    null => t.sf.unit_missing,
    'уп' => t.sf.price_per_pack,
    'шт' => t.sf.price_per_piece,
    _ => t.sf.price_unit(unit: name),
  };

  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    final groups =
        widget.groups.entries.where((e) => e.value.isNotEmpty).toList()
          ..sort((a, b) => b.value.last.date.compareTo(a.value.last.date));
    if (groups.isEmpty) return Text(s.price_missing, style: context.caption);
    final list = groups[group].value;
    final last = list.length - 1;
    final active = cursor ?? last;
    final point = list[active];
    final change = list.last.price - list.first.price;
    final cheapest = list.reduce((a, b) => a.price < b.price ? a : b);
    void move(int i) {
      if (i != active && i >= 0 && i < list.length) setState(() => cursor = i);
    }

    return Panel(
      color: context.tones.surfaceContainerLow,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.price_history, style: context.subhead),
          const SizedBox(height: 8),
          if (groups.length == 1)
            Text(unitLabel(point.unit), style: context.caption)
          else
            Wrap(
              spacing: 6,
              children: [
                for (final (i, option) in groups.indexed)
                  ChoiceChip(
                    selected: i == group,
                    showCheckmark: false,
                    label: Text(unitLabel(option.key)),
                    onSelected: (_) => setState(() {
                      group = i;
                      cursor = null;
                    }),
                  ),
              ],
            ),
          if (last > 0) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: Metric(s.price_earliest, list.first.price)),
                const SizedBox(width: 8),
                Expanded(child: Metric(s.price_recent, list.last.price)),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: Text(s.price_change, style: context.caption)),
                Flexible(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Amount(
                      change,
                      prefix: change > 0 ? '+' : '',
                      style: context.subhead.copyWith(
                        color: change > 0
                            ? context.tones.error
                            : change < 0
                            ? context.positive
                            : null,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: LayoutBuilder(
                builder: (ctx, box) {
                  void select(Offset local) {
                    final fraction = (local.dx / box.maxWidth).clamp(0, 1);
                    move((last * fraction).round());
                  }

                  return Semantics(
                    label: s.price_series(
                      index: active + 1,
                      count: list.length,
                    ),
                    onIncrease: active < last ? () => move(active + 1) : null,
                    onDecrease: active > 0 ? () => move(active - 1) : null,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      excludeFromSemantics: true,
                      onTapUp: (d) => select(d.localPosition),
                      onHorizontalDragUpdate: (d) => select(d.localPosition),
                      child: LinePlot(
                        list.map((p) => p.price).toList(),
                        color: ctx.tones.primary,
                        height: 96,
                        focusedPoint: active,
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final p in [list.first, list.last])
                  Flexible(
                    child: Text(
                      DateFormat('dd.MM.yy').format(p.date),
                      style: context.caption,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(s.price_select, style: context.caption),
            Row(
              children: [
                IconButton(
                  onPressed: active > 0 ? () => move(active - 1) : null,
                  icon: const Icon(Icons.chevron_left_rounded),
                  tooltip: s.price_before,
                ),
                Expanded(
                  child: TextButton(
                    onPressed: () => move(list.indexOf(cheapest)),
                    child: Text(s.price_cheapest, textAlign: TextAlign.center),
                  ),
                ),
                IconButton(
                  onPressed: active < last ? () => move(active + 1) : null,
                  icon: const Icon(Icons.chevron_right_rounded),
                  tooltip: s.price_after,
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Semantics(
            container: true,
            button: true,
            child: Material(
              color: context.tones.surface,
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => widget.onOpen(point.transactionId),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              point.store,
                              style: context.subhead,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              dateLabel(point.date, time: true),
                              style: context.caption,
                            ),
                            const SizedBox(height: 4),
                            Amount(
                              point.price,
                              style: context.subhead.copyWith(
                                color: context.tones.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.arrow_forward_rounded,
                        semanticLabel: s.price_open,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (list.any((e) => e.converted)) ...[
            const SizedBox(height: 8),
            Text(
              s.price_basis(unit: point.unit == 'кг' ? 'г' : 'мл'),
              style: context.caption,
            ),
          ],
        ],
      ),
    );
  }
}
