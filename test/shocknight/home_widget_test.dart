import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:monekin/app/shocknight/home_panel.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/shocknight/ledger_service.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';
import 'package:monekin/core/models/imports/draft.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

import 'database_fixture.dart';

Future<void> setupUi() async {
  await initializeDateFormatting('ru');
  await LocaleSettings.setLocale(AppLocale.ru);
  for (final font in ['Nunito', 'Jost']) {
    final loader = FontLoader(font);
    for (final weight in ['Regular', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/$font/$font-$weight.ttf'));
    }
    await loader.load();
  }
  final icon = FontLoader('MaterialIcons');
  icon.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icon.load();
}

Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
  const path = String.fromEnvironment('SCREENSHOTS');
  if (path.isEmpty) return;
  await tester.runAsync(() async {
    final box =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await box.toImage(pixelRatio: 1.75);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(path).create(recursive: true);
    await File('$path/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

Widget testApp(
  Widget page,
  GlobalKey frame, {
  bool night = false,
  double scale = 1,
}) => TranslationProvider(
  child: MaterialApp(
    locale: const Locale('ru'),
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('ru')],
    theme: ThemeData(
      useMaterial3: true,
      fontFamily: 'Nunito',
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff405db0),
        brightness: night ? Brightness.dark : Brightness.light,
      ),
    ),
    home: Builder(
      builder: (ctx) => RepaintBoundary(
        key: frame,
        child: MediaQuery(
          data: MediaQuery.of(ctx)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            backgroundColor: night
                ? const Color(0xff11141d)
                : const Color(0xfff4f6fb),
            body: SafeArea(child: page),
          ),
        ),
      ),
    ),
  ),
);

Future<void> addExample(AppDB db) async {
  final now = DateTime.now();
  FinanceDraft item(
    String title,
    int amount,
    String category,
    int minute, {
    FlowKind kind = FlowKind.expense,
  }) => FinanceDraft(
    merchant: title,
    totalMinor: amount,
    categoryId: category,
    date: DateTime(now.year, now.month, now.day, 0, minute),
    kind: kind,
    source: DraftSource.manual,
  );
  await LedgerService(db).saveBatch(
    [
      item('Зарплата', 13500000, '10', 1, kind: FlowKind.income),
      item('Лента', 701730, '2_2', 6),
      item('АЗС', 532700, '5_2', 5),
      item('Ozon', 214000, '3_4', 4),
      item('Кофейня', 73500, '2_1', 3),
    ],
    confirmed: true,
    action: ImportAction.separate,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  late FinanceReport empty, data;
  setUpAll(setupUi);
  setUp(() async {
    db = await financeFixture();
    PrivateModeService.instance.setPrivateMode(false);
    final month = ReportWindow.forDate(DateTime.now());
    empty = await AnalyticsService(db).report(month);
    await addExample(db);
    data = await AnalyticsService(db)
        .report(month, now: DateTime.now().add(const Duration(days: 1)));
  });
  tearDown(() async {
    await db.close();
  });
  for (final (width, height, night, scale) in [
    (390.0, 844.0, false, 1.0),
    (320.0, 640.0, true, 1.15),
    (412.0, 892.0, true, 1.0),
    (360.0, 760.0, false, 1.35),
  ]) {
    testWidgets('ruble dashboard $width at scale $scale', (tester) async {
      tester.view.physicalSize = Size(width, height);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      int tab = 0;
      final report = width == 360 ? empty : data;
      await tester.pumpWidget(
        testApp(
          HomePanel(
            db,
            report,
            tab: (v) => tab = v,
            openMenu: () {},
            voice: () {},
            receipt: () {},
            gmail: () {},
            backup: () {},
            gmailState: t.sf.disconnected,
            backupState: t.sf.never,
          ),
          key,
          night: night,
          scale: scale,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(t.sf.balance), findsOneWidget);
      await capture(tester, key, 'home-${width.toInt()}');
      await tester.tap(find.text(t.sf.chat));
      expect(tab, 4);
      await tester.tap(find.byTooltip(t.sf.private_on));
      await tester.pumpAndSettle();
      expect(find.text('•••••'), findsWidgets);
      await tester.tap(find.text(t.sf.expense));
      await tester.pumpAndSettle();
      expect(find.text(t.sf.new_entry), findsOneWidget);
      expect(tester.takeException(), isNull);
      await capture(tester, key, 'entry-${width.toInt()}');
      await tester.tap(find.byTooltip(t.sf.close).last);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).first, const Offset(0, -740));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
