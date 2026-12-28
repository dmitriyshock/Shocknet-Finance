import 'dart:math' as math;

import 'package:intl/intl.dart';

import 'components.dart';

Color _segmentColor(FinanceReport report, Slice s) {
  final used = <Color>{};
  for (final slice in report.categoryTotals) {
    var candidate = categoryColor(report.categories[slice.category]);
    if (used.contains(candidate)) {
      candidate =
          Palette.hues.where((color) => !used.contains(color)).firstOrNull ??
          HSLColor.fromAHSL(
            1,
            (137.508 * used.length) % 360,
            .52,
            .52,
          ).toColor();
    }
    if (slice == s) return candidate;
    used.add(candidate);
  }
  return Palette.hues.last;
}

String basketLabel(int count) {
  final s = t.sf;
  if (LocaleSettings.currentLocale.languageCode != 'ru') {
    return count == 1 ? s.basket_one : s.basket_many;
  }
  if (count % 100 >= 11 && count % 100 <= 14) return s.basket_many;
  return switch (count % 10) {
    1 => s.basket_one,
    2 || 3 || 4 => s.basket_few,
    _ => s.basket_many,
  };
}

class CategoryRing extends StatelessWidget {
  const CategoryRing(
    this.report, {
    super.key,
    required this.onTap,
    this.diameter = 130,
  });
  final FinanceReport report;
  final ValueChanged<Slice> onTap;
  final double diameter;
  @override
  Widget build(BuildContext context) {
    final slices = report.categoryTotals.where((e) => e.minor > 0).toList();
    final total = MinorUnits.sum(slices.map((e) => e.minor));
    final colors = [
      for (final category in slices) _segmentColor(report, category),
    ];
    final weights = [for (final slice in slices) slice.minor / total];
    return Semantics(
      label: t.sf.breakdown,
      child: GestureDetector(
        onTapUp: (tap) {
          final delta = tap.localPosition - Offset(diameter / 2, diameter / 2);
          if (delta.distance < diameter * .27 ||
              delta.distance > diameter * .53) {
            return;
          }
          final angle = ((delta.direction + math.pi / 2) / (2 * math.pi)) % 1;
          double end = 0;
          for (final (index, weight) in weights.indexed) {
            end += weight;
            if (angle <= end) {
              onTap(slices[index]);
              break;
            }
          }
        },
        child: SizedBox.square(
          dimension: diameter,
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 620),
            curve: Curves.easeOutCubic,
            builder: (context, v, child) => CustomPaint(
              painter: _RingPainter(
                weights,
                colors,
                context.tones.surfaceContainerHigh,
                v,
              ),
              child: child,
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${report.purchases}',
                    style: context.heading.copyWith(fontSize: 24),
                  ),
                  Text(
                    basketLabel(report.purchases),
                    style: context.caption.copyWith(fontSize: 11),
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

class _RingPainter extends CustomPainter {
  const _RingPainter(this.weights, this.colors, this.track, this.progress);
  final List<double> weights;
  final List<Color> colors;
  final Color track;
  final double progress;
  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width * .126;
    final rect = (Offset.zero & size).deflate(width / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = track;
    if (weights.isEmpty || progress < 1) canvas.drawOval(rect, paint);
    var start = -math.pi / 2;
    for (final (i, weight) in weights.indexed) {
      final angle = weight * math.pi * 2 * progress;
      final gap = weights.length == 1 ? 0.0 : math.min(.052, angle * .10);
      paint.color = colors[i];
      canvas.drawArc(rect, start + gap / 2, angle - gap, false, paint);
      start += angle;
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.weights != weights ||
      old.progress != progress ||
      old.track != track ||
      old.colors != colors;
}

class SpendingPanel extends StatelessWidget {
  const SpendingPanel(
    this.report, {
    super.key,
    required this.onCategory,
    this.onAll,
    this.compact = false,
  });
  final FinanceReport report;
  final ValueChanged<Slice> onCategory;
  final VoidCallback? onAll;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final slices = report.categoryTotals;
    final overview = slices.take(compact ? 4 : 5).toList();
    final chart = CategoryRing(
      report,
      onTap: onCategory,
      diameter: compact ? 108 : 132,
    );
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle(
            compact
                ? t.sf.month_expenses(
                    month: monthLabel(report.window.start).toLowerCase(),
                  )
                : t.sf.breakdown,
            trailing: onAll == null
                ? null
                : IconButton(
                    tooltip: t.sf.analysis,
                    visualDensity: VisualDensity.compact,
                    onPressed: onAll,
                    icon: const Icon(Icons.arrow_forward_rounded, size: 20),
                  ),
          ),
          Amount(report.expense, style: context.heading.copyWith(fontSize: 26)),
          const SizedBox(height: 14),
          if (slices.isEmpty)
            Row(
              children: [
                chart,
                const SizedBox(width: 16),
                Expanded(child: Text(t.sf.empty_chart, style: context.caption)),
              ],
            )
          else
            LayoutBuilder(
              builder: (context, box) {
                final legend = Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final s in overview)
                      InkWell(
                        onTap: () => onCategory(s),
                        borderRadius: BorderRadius.circular(9),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              Container(
                                width: 9,
                                height: 9,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _segmentColor(report, s),
                                ),
                              ),
                              const SizedBox(width: 7),
                              Expanded(
                                flex: 5,
                                child: Text(
                                  s.label,
                                  style: context.caption.copyWith(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 2,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                flex: 4,
                                child: Align(
                                  alignment: Alignment.centerRight,
                                  child: Amount(
                                    s.minor,
                                    style: context.subhead.copyWith(
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
                if (box.maxWidth < 258 ||
                    MediaQuery.textScalerOf(context).scale(14) > 18) {
                  return Column(
                    children: [chart, const SizedBox(height: 10), legend],
                  );
                }
                return Row(
                  children: [
                    chart,
                    const SizedBox(width: 16),
                    Expanded(child: legend),
                  ],
                );
              },
            ),
          if (!compact && slices.length > overview.length) ...[
            const Divider(height: 24),
            for (final s in slices.skip(overview.length))
              InkWell(
                onTap: () => onCategory(s),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Icon(
                        Icons.circle,
                        size: 10,
                        color: _segmentColor(report, s),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(s.label, style: context.caption)),
                      Flexible(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: Amount(s.minor),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class ActivityChart extends StatelessWidget {
  const ActivityChart(this.report, {super.key, required this.onDay});
  final FinanceReport report;
  final void Function(DateTime, DateTime) onDay;
  @override
  Widget build(BuildContext context) {
    final points = report.timeline();
    if (points.isEmpty) return const SizedBox.shrink();
    final m = points
        .map((e) => math.max(e.income.abs(), e.expense.abs()))
        .fold<int>(1, math.max);
    final format = DateFormat(
      report.window.days > 93 ? 'MMM yy' : 'dd.MM',
      'ru',
    );
    final income = context.positive;
    const expense = Color(0xFF8C80DC);
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(t.sf.trend, style: context.subhead),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Metric(t.sf.incomes, report.income, color: income),
              ),
              Expanded(
                child: Metric(t.sf.expenses, report.expense, color: expense),
              ),
            ],
          ),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (context, box) {
              final width = math.max(box.maxWidth, points.length * 10.0);
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: width,
                  height: 130,
                  child: Column(
                    children: [
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            for (final (i, p) in points.indexed)
                              Expanded(
                                child: Semantics(
                                  button: true,
                                  label: dateLabel(p.date),
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => onDay(
                                      p.date,
                                      i + 1 < points.length
                                          ? points[i + 1].date
                                          : report.window.end,
                                    ),
                                    child: Align(
                                      alignment: Alignment.bottomCenter,
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 42,
                                        ),
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.end,
                                          children: [
                                            for (final (value, color) in [
                                              (p.income, income),
                                              (p.expense, expense),
                                            ])
                                              Expanded(
                                                child: AnimatedContainer(
                                                  margin:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: .7,
                                                      ),
                                                  duration: const Duration(
                                                    milliseconds: 320,
                                                  ),
                                                  height: value == 0
                                                      ? 2
                                                      : math.max(
                                                          4,
                                                          99 * value.abs() / m,
                                                        ),
                                                  decoration: BoxDecoration(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          6,
                                                        ),
                                                    color: value == 0
                                                        ? context
                                                              .tones
                                                              .outlineVariant
                                                        : color,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          for (final idx in {
                            0,
                            points.length ~/ 2,
                            points.length - 1,
                          })
                            Text(
                              format.format(points[idx].date),
                              style: context.caption.copyWith(fontSize: 11),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 12),
          Text(t.sf.chart_help, style: context.caption),
        ],
      ),
    );
  }
}

class Metric extends StatelessWidget {
  const Metric(this.label, this.amount, {super.key, this.color});
  final String label;
  final int amount;
  final Color? color;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: context.caption),
      const SizedBox(height: 5),
      Amount(
        amount,
        style: context.subhead.copyWith(fontSize: 18, color: color),
      ),
    ],
  );
}

class LinePlot extends StatelessWidget {
  const LinePlot(
    this.values, {
    super.key,
    required this.color,
    this.fill = true,
    this.height = 72,
    this.focusedPoint,
  });
  final List<int> values;
  final Color color;
  final bool fill;
  final double height;
  final int? focusedPoint;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    width: double.infinity,
    child: TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 460),
      curve: Curves.easeOut,
      builder: (context, t, _) => CustomPaint(
        painter: _LinePainter(values, color, fill, t, focusedPoint),
      ),
    ),
  );
}

class _LinePainter extends CustomPainter {
  const _LinePainter(
    this.values,
    this.color,
    this.fill,
    this.progress,
    this.focusedPoint,
  );
  final List<int> values;
  final Color color;
  final bool fill;
  final double progress;
  final int? focusedPoint;
  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final min = values.reduce(math.min), max = values.reduce(math.max);
    final w = size.width / (math.max(1, values.length - 1));
    final path = Path();
    Offset? cursor;
    for (final (i, v) in values.indexed) {
      final x = w * i;
      final y = max == min
          ? size.height / 2
          : 5 + (size.height - 10) * (1 - (v - min) / (max - min));
      if (i == focusedPoint) cursor = Offset(x, y);
      if (i == 0) {
        path.moveTo(0, y);
      } else {
        path.lineTo(x, y);
      }
      if (values.length == 1) {
        canvas.drawCircle(Offset(x, y), 3, Paint()..color = color);
      }
    }
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width * progress, size.height));
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.4
      ..color = color;
    canvas.drawPath(path, line);
    if (fill && values.length > 1) {
      path
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
      canvas.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color.withValues(alpha: .21), color.withValues(alpha: 0)],
          ).createShader(Offset.zero & size),
      );
    }
    canvas.restore();
    if (cursor != null && cursor.dx <= size.width * progress) {
      canvas.drawLine(
        Offset(cursor.dx, 0),
        Offset(cursor.dx, size.height),
        Paint()
          ..color = color.withValues(alpha: .28)
          ..strokeWidth = 1.5,
      );
      canvas.drawCircle(
        cursor,
        8,
        Paint()..color = color.withValues(alpha: .22),
      );
      canvas.drawCircle(cursor, 4, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      old.values != values ||
      old.color != color ||
      old.progress != progress ||
      old.focusedPoint != focusedPoint ||
      old.fill != fill;
}
