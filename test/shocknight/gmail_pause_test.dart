import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/gmail_page.dart';
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/gmail_sync.dart';
import 'package:monekin/core/services/shocknight/gmail_api.dart';

import 'database_fixture.dart';
import 'google_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp;
import 'memory_vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(setupUi);
  testWidgets(
    'Pause finishes only the current Gmail message and keeps the mailbox page open for resuming',
    (tester) async {
      final db = await financeFixture();
      addTearDown(db.close);
      final google = FakeGoogle();
      final jobs = MemoryJobs();
      final links = CloudLinks(
        db,
        vault: MemoryVault(),
        google: google,
        jobs: jobs,
      );
      final release = Completer<void>();
      final processed = <String>[];
      http.Response ok(Object data) =>
          http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
      final sync = GmailSync(
        links,
        client: MockClient((request) async {
          final id = request.url.pathSegments.last;
          if (id == 'profile') {
            return ok({'emailAddress': google.account, 'historyId': '77'});
          }
          if (id == 'messages') {
            return ok({
              'messages': [
                {'id': 'one'},
                {'id': 'two'},
              ],
            });
          }
          expect(request.url.queryParameters['format'], 'metadata');
          processed.add(id);
          if (id == 'one') await release.future;
          return ok({
            'internalDate': '1766311200000',
            'sizeEstimate': 30000000,
            'payload': {
              'headers': [
                {'name': 'From', 'value': '<billing@ofd.ru>'},
                {'name': 'Subject', 'value': 'Кассовый чек'},
              ],
            },
          });
        }),
      );
      addTearDown(sync.close);
      final key = await sync.configure(
        account: 'sf-card',
        filter: MailFilter(),
      );
      await tester.pumpWidget(testApp(GmailPage(db, sync: sync), GlobalKey()));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(t.sf.refresh));
      await tester.tap(find.text(t.sf.refresh));
      for (int i = 0; i < 30 && processed.isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(processed, ['one']);
      await tester.pump();
      await tester.tap(find.text(t.sf.cancel));
      await tester.pump();
      expect(find.text(t.sf.mail_stopping), findsOneWidget);
      expect(find.text(t.sf.cancel), findsNothing);
      release.complete();
      await tester.pumpAndSettle();
      expect(processed, ['one']);
      expect((await links.link(key))!.cursor, isNull);
      expect(jobs.scheduled[key], 30);
      expect(await db.select(db.sfImports).get(), hasLength(1));
      expect(find.text(t.sf.mail_pending), findsOneWidget);
      expect(find.text(t.sf.continue_sync), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      final grants = google.grants.length;
      final checkpoint = (await links.link(key))!.nextPage;
      google.authorized = false;
      for (final enable in [false, true]) {
        final menu = find.byTooltip(t.sf.actions);
        await tester.ensureVisible(menu);
        await tester.pumpAndSettle();
        await tester.tap(menu);
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(enable ? t.sf.mail_start_auto : t.sf.mail_stop_auto),
        );
        await tester.pumpAndSettle();
        expect((await links.link(key))!.nextPage, checkpoint);
        expect((await links.link(key))!.enabled, enable ? 1 : 0);
        expect(jobs.scheduled[key], enable ? 30 : null);
        expect(google.grants, hasLength(grants));
        expect(processed, ['one']);
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
      }
      google.authorized = true;
      await tester.ensureVisible(find.text(t.sf.continue_sync));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.sf.continue_sync));
      await tester.pumpAndSettle();
      expect(processed, ['one', 'two']);
      expect((await links.link(key))!.cursor, '77');
      expect(await db.select(db.sfImports).get(), hasLength(2));
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
