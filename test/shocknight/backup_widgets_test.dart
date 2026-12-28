import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/backup_page.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/core/database/services/shocknight/backup_service.dart';
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';

import 'database_fixture.dart';
import 'google_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp, capture;
import 'memory_vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  late BackupService backup;
  final dir = Directory.systemTemp.createTempSync('sn_backup_ui');
  setUpAll(setupUi);
  tearDownAll(() => dir.deleteSync(recursive: true));
  setUp(() async {
    db = await financeFixture();
    final vault = MemoryVault();
    backup = BackupService(
      CloudLinks(db, vault: vault, google: FakeGoogle(), jobs: MemoryJobs()),
      recovery: RecoveryFile(db, vault, directory: dir),
    );
  });
  tearDown(() async {
    backup.close();
    await db.close();
  });
  for (final width in [320.0, 390.0]) {
    testWidgets('password confirmation and safe defaults $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, width > 350 ? 840 : 640);
      addTearDown(tester.view.reset);
      final frame = GlobalKey();
      await tester.pumpWidget(
        testApp(
          BackupPage(db, service: backup),
          frame,
          night: width == 320,
          scale: width == 320 ? 1.13 : 1,
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 90));
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await capture(tester, frame, 'backup-${width.toInt()}');
      expect(find.text(t.sf.backup_create), findsOneWidget);
      await tester.tap(find.text(t.sf.backup_create));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final passwords = find.byType(TextField);
      expect(passwords, findsNWidgets(2));
      expect(tester.widget<TextField>(passwords.first).obscureText, true);
      await tester.enterText(passwords.first, 'короткий');
      await tester.ensureVisible(find.text(t.sf.proceed));
      await tester.tap(find.text(t.sf.proceed));
      await tester.pumpAndSettle();
      expect(find.text(t.sf.backup_length), findsNWidgets(2));
      await tester.enterText(passwords.first, 'достаточно длинный пароль');
      await tester.enterText(passwords.last, 'другой длинный пароль');
      await tester.ensureVisible(find.text(t.sf.proceed));
      await tester.tap(find.text(t.sf.proceed));
      await tester.pumpAndSettle();
      expect(find.text(t.sf.backup_wrong), findsOneWidget);
      await tester.ensureVisible(find.text(t.sf.cancel));
      await tester.tap(find.text(t.sf.cancel));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 90));
      });
      await tester.pumpAndSettle();
      expect(await backup.links.accounts(GoogleService.drive), isEmpty);
      expect(await db.option(BackupService.localStamp), isNull);
    });
  }
}
