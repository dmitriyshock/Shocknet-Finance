import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/charts.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/product_prices.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp, capture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(setupUi);
  final period = ReportWindow.forDate(DateTime(2026, 1));
  final date = DateTime(2026, 1, 1, 11, 45);
  FinanceDraft purchase(
    int day,
    String? unit,
    String store,
    int? price,
    int amount, {
    int quantity = 1,
    bool split = false,
  }) {
    return FinanceDraft(
      merchant: store,
      date: date.add(Duration(days: day - 1)),
      source: DraftSource.file,
      receipt: true,
      accountId: 'sf-card',
      totalMinor: amount,
      items: [
        LineItem(
          name: 'Креветки',
          totalMinor: amount,
          quantityMicros: quantity * 1000000,
          unit: unit,
          priceMinor: price,
        ),
      ],
      payments: split
          ? [Payment('sf-card', amount - 10), const Payment('sf-cash', 10)]
          : [],
    );
  }

  Future<FinanceReport> sample(AppDB db) async {
    await LedgerService(db).saveBatch([
      purchase(1, 'г', 'Лента', 270, 135000, quantity: 500, split: true),
      purchase(2, 'КГ.', 'Пятёрочка', 200001, 200001),
      purchase(4, 'уп.', 'Магнит', 20000, 20000),
      purchase(5, 'кг', 'Перекрёсток', 250100, 250100),
      purchase(7, 'кг', 'Рынок', null, 189900),
    ]);
    return AnalyticsService(db).report(period);
  }

  test('unit comparisons use exact decimal conversions and never infer missing data', () {
    expect(comparablePrice(14, ' мл '), (
      unit: 'л',
      price: 14000,
      converted: true,
    ));
    expect(comparablePrice(14000, 'L').unit, 'л');
    expect(comparablePrice(19, 'ШТ.').unit, 'шт');
    expect(comparablePrice(19, 'упаковка').unit, 'уп');
    expect(comparablePrice(3, '').unit, isNull);
    expect(comparablePrice(12, null).unit, isNull);
    expect(comparablePrice(99, 'кор./10').unit, 'кор./10');
    expect(comparablePrice(MinorUnits.max, 'г'), (
      price: MinorUnits.max,
      unit: 'г',
      converted: false,
    ));
  });

  test(
    'a split receipt gives one price. Kg and package prices are not compared',
    () async {
      final db = await financeFixture();
      addTearDown(db.close);
      final report = await sample(db);
      final product = report.products.single;
      expect(product.count, 5);
      expect(product.minor, 795001);
      expect(product.firstPrice, isNull);
      expect(product.lastPrice, isNull);
      final series = report.priceSeries(product.key);
      expect(series.keys.toSet(), {'кг', 'уп'});
      final kg = series['кг']!;
      expect(kg.map((p) => p.price), [270000, 200001, 250100]);
      expect(kg.map((p) => p.store), ['Лента', 'Пятёрочка', 'Перекрёсток']);
      expect(kg.map((p) => p.date.day), [1, 2, 5]);
      expect(kg.first.converted, isTrue);
      expect(series['уп']!.single.price, 20000);
      final original = report.entries.singleWhere(
        (e) => e.id == kg.first.transactionId,
      );
      expect(original.details.single.item.unit, 'г');
      expect(original.details.single.item.unitMinor, 270);
      expect(report.priceSeries('чужой товар'), isEmpty);
    },
  );

  test(
    'missing measure and missing price are distinct. Refund has no new price',
    () async {
      final db = await financeFixture();
      addTearDown(db.close);
      final ledger = LedgerService(db);
      final first = await ledger.save(purchase(2, null, 'Лента', 4010, 4010));
      await ledger.save(purchase(3, null, 'Магнит', 4200, 4200));
      await ledger.save(purchase(4, 'кг', 'Рынок', null, 2100));
      await ledger.save(
        FinanceDraft(
          source: DraftSource.manual,
          merchant: 'Лента',
          totalMinor: 4010,
          date: DateTime(2026, 1, 6),
          accountId: 'sf-card',
          kind: FlowKind.refund,
          refundOf: first.tx,
        ),
      );
      final report = await AnalyticsService(db).report(period);
      expect(report.products.single.minor, 6300);
      expect(report.products.single.firstPrice, 4010);
      expect(report.products.single.lastPrice, 4200);
      expect(report.priceSeries('креветки')[null]!.map((p) => p.price), [
        4010,
        4200,
      ]);
    },
  );

  for (final width in [320.0, 390.0]) {
    testWidgets(
      'price chart changes units and links the selected store to its payment $width',
      (tester) async {
        final db = await financeFixture();
        addTearDown(db.close);
        final report = await sample(db);
        final source = report.priceSeries(report.products.single.key);
        final key = GlobalKey();
        String? opened;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 844);
        addTearDown(tester.view.reset);
        final s = t.sf;
        await tester.pumpWidget(
          testApp(
            ListView(
              padding: const EdgeInsets.all(14),
              children: [
                Text(
                  'Креветки',
                  style: const TextStyle(
                    fontFamily: 'Jost',
                    fontWeight: FontWeight.w700,
                    fontSize: 26,
                  ),
                ),
                const SizedBox(height: 14),
                ProductPrices(source, onOpen: (id) => opened = id),
              ],
            ),
            key,
            night: width == 320,
            scale: width == 320 ? 1.18 : 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Перекрёсток'), findsOneWidget);
        final plot = find.byType(LinePlot);
        final box = tester.getRect(plot);
        await tester.tapAt(box.centerLeft + const Offset(2, 0));
        await tester.pumpAndSettle();
        expect(find.text('Лента'), findsOneWidget);
        await tester.tap(find.byTooltip(s.price_after));
        await tester.pumpAndSettle();
        expect(find.text('Пятёрочка'), findsOneWidget);
        await tester.tap(find.byTooltip(s.price_before));
        await tester.pumpAndSettle();
        expect(find.text('Лента'), findsOneWidget);
        await tester.tap(find.text(s.price_cheapest));
        await tester.pumpAndSettle();
        expect(find.text('Пятёрочка'), findsOneWidget);
        await capture(tester, key, 'prices-${width.toInt()}');
        await tester.ensureVisible(find.text('Пятёрочка'));
        // Accessibility services use the centre of this node to open the
        // linked receipt. Its bounds must not include the interactive graph.
        await tester.pumpAndSettle();
        final action = tester.getSemantics(find.text('Пятёрочка'));
        expect(action.label, contains(s.price_open));
        expect(action.label, isNot(contains(s.price_history)));
        expect(action.rect.height, lessThan(180));
        await tester.tap(find.text('Пятёрочка'));
        expect(opened, source['кг']![1].transactionId);
        await tester.ensureVisible(find.text(s.price_per_pack));
        await tester.tap(find.text(s.price_per_pack));
        await tester.pumpAndSettle();
        expect(find.text('Магнит'), findsOneWidget);
        expect(plot, findsNothing);
        expect(find.text(s.price_change), findsNothing);
        PrivateModeService.instance.setPrivateMode(true);
        addTearDown(() => PrivateModeService.instance.setPrivateMode(false));
        await tester.pumpAndSettle();
        expect(find.text('•••••'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }
}
