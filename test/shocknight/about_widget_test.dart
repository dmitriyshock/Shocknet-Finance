import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/settings/about.page.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'home_widget_test.dart' show setupUi, testApp;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(setupUi);
  testWidgets(
    'about page includes source, user-initiated updates and attribution offline',
    (tester) async {
      PackageInfo.setMockInitialValues(
        appName: 'Shocknet Finance',
        packageName: 'com.shocknight.finance',
        version: '1.0.0',
        buildNumber: '1',
        buildSignature: '',
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        testApp(const AboutPage(), GlobalKey(), scale: 1.19),
      );
      await tester.pumpAndSettle();
      expect(find.text('Shocknet Finance'), findsOneWidget);
      expect(find.textContaining('1.0.0'), findsOneWidget);
      expect(find.textContaining('Enrique Lozano'), findsOneWidget);
      expect(find.text(t.sf.check_reason), findsOneWidget);
      expect(find.text(t.sf.check_version), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -510));
      await tester.pumpAndSettle();
      expect(find.text(t.sf.about_source), findsOneWidget);
      expect(find.text('GNU AGPL 3.0'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
