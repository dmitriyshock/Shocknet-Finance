import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/export_page.dart';
import 'package:monekin/core/services/shocknight/documents.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show addExample, capture, setupUi, testApp;

class _Files extends DeviceDocuments {
  String? saved;
  @override
  Future<bool> save(String fileName, String mime, Uint8List data) async {
    saved = utf8.decode(data);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  setUpAll(setupUi);
  setUp(() async {
    db = await financeFixture();
    await addExample(db);
  });
  tearDown(() async {
    await db.close();
  });
  for (final width in [320.0, 390.0]) {
    testWidgets(
      'export confirms full history and can save the selection $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, width > 350 ? 840 : 640);
        addTearDown(tester.view.reset);
        final frame = GlobalKey();
        final files = _Files();
        await tester.pumpWidget(
          testApp(
            ExportPage(db, documents: files),
            frame,
            night: width == 320,
            scale: width == 320 ? 1.13 : 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await capture(tester, frame, 'export-${width.toInt()}');
        await tester.tap(find.text('JSON'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(t.sf.export_json));
        await tester.pumpAndSettle();
        expect(find.text(t.sf.export_notes), findsNothing);
        await tester.tap(find.text(t.sf.export_save));
        await tester.pumpAndSettle();
        expect(files.saved, isNull);
        await tester.tap(find.text(t.sf.cancel));
        await tester.pumpAndSettle();
        expect(files.saved, isNull);
        await tester.tap(find.text(t.sf.export_json));
        await tester.pumpAndSettle();
        await tester.tap(find.text(t.sf.export_save));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(jsonDecode(files.saved!)['format'], 'shocknet.import');
        expect(find.text(t.sf.export_file_ok), findsOneWidget);
      },
    );
  }
}
