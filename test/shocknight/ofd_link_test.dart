import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/app/shocknight/charts.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/app/shocknight/receipt_flow.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/ofd_link.dart';

import 'database_fixture.dart';
import 'home_widget_test.dart' show setupUi, testApp;
import 'receipt_parser_test.dart' show ofdExample;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const url = 'https://receipt.taxcom.ru/Receipt/Index?fp=0071&s=700.00';
  final tax = Uri.parse(url);
  const ofd = 'https://check.ofd.ru/Rec/abc123456789';
  test(
    'only inert anchor destinations and explicit HTTPS URLs are considered',
    () {
      expect(OfdLink.extract('Чек: $url.'), [tax]);
      expect(
        OfdLink.extract('''
      <script>$ofd</script><img src="$ofd"><style>$ofd</style>
      <a href="${url.replaceAll('&', '&amp;')}">$ofd</a>
      <a href="$url">дубль</a>
    '''),
        [tax],
      );
      expect(OfdLink.extract('$ofd\n$url'), [Uri.parse(ofd), tax]);
      for (final value in [
        'http://receipt.taxcom.ru/?fp=0071&s=700',
        'https://receipt.taxcom.ru.invalid/?fp=0071&s=700',
        'https://127.0.0.1/Rec/123456',
        'https://user:pass@check.ofd.ru/rec/12345678',
        'https://check.ofd.ru@invalid.example/rec/12345678',
        'https://check.ofd.ru:8443/rec/12345678',
        'https://check.ofd.ru/%2e%2e/rec/12345678',
        'https://check.ofd.ru/rec/../../../other',
        'https://check.ofd.ru/redirect/ABCDEF',
        'https://check.ofd.ru/rec/abc123?url=https://invalid.example',
        '$url&fp=12',
        '$url&token=secret',
        '$url#section',
        'https://receipt.taxcom.ru/Receipt/Index?s=1',
      ]) {
        expect(OfdLink.extract(value), isEmpty, reason: value);
      }
    },
  );
  test('link reads one matched fiscal document without credentials or automatic redirects', () async {
    int calls = 0;
    final client = MockClient((request) async {
      calls++;
      expect(request.url, tax);
      expect(request.method, 'GET');
      expect(request.followRedirects, isFalse);
      expect(
        request.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains(anyOf('cookie', 'authorization', 'referer'))),
      );
      return http.Response.bytes(
        utf8.encode(ofdExample),
        200,
        headers: {'content-type': 'text/plain; charset=UTF-8'},
      );
    });
    final result = await OfdLink.download(
      tax,
      source: DraftSource.shared,
      client: client,
    );
    expect(result.needsReview, isTrue);
    expect(result.totalMinor, 70000);
    expect(result.items, hasLength(3));
    expect(result.fileHash, isNotNull);
    expect(result.toJson().toString(), isNot(contains('taxcom')));
    expect(calls, 1);
  });
  test('reject redirects, mismatched totals, bulk imports, non-receipts and unapproved origins', () async {
    for (final response in [
      http.Response(
        'see another URL',
        302,
        headers: {'location': 'https://example.com/'},
      ),
      http.Response.bytes(
        utf8.encode(ofdExample.replaceAll('700,00', '690,00')),
        200,
        headers: {'content-type': 'text/plain'},
      ),
      http.Response.bytes(
        utf8.encode(ofdExample.replaceAll('0071', '1234')),
        200,
        headers: {'content-type': 'text/plain'},
      ),
      http.Response.bytes(
        utf8.encode(ofdExample),
        200,
        headers: {'content-type': 'application/zip'},
      ),
      http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'format': 'shocknet.import',
            'version': 1,
            'operations': [
              {
                'merchant': 'Лента',
                'date': '2025-12-21',
                'totalMinor': 70000,
                'receipt': true,
              },
            ],
          }),
        ),
        200,
        headers: {'content-type': 'application/json'},
      ),
      http.Response(
        'login required',
        200,
        headers: {'content-type': 'text/html'},
      ),
    ]) {
      int calls = 0;
      final client = MockClient((request) async {
        calls++;
        return response;
      });
      await expectLater(
        OfdLink.download(tax, source: DraftSource.gmail, client: client),
        throwsA(
          isA<ServiceFailure>().having(
            (e) => e.toString(),
            'no path',
            isNot(contains('0071')),
          ),
        ),
      );
      expect(calls, 1);
      await expectLater(
        OfdLink.download(
          Uri.parse('https://invalid.example/'),
          source: DraftSource.file,
          client: client,
        ),
        throwsA(isA<ServiceFailure>()),
      );
      expect(calls, 1);
    }
  });
  group('review screen', () {
    setUpAll(setupUi);
    test('purchase noun agrees with the number in the chart', () {
      expect([1, 2, 5, 11, 14, 21, 32, 115].map(basketLabel), [
        'покупка',
        'покупки',
        'покупок',
        'покупок',
        'покупок',
        'покупка',
        'покупки',
        'покупок',
      ]);
    });
    testWidgets(
      'no loading before consent and no posting before confirmation',
      (tester) async {
        final db = await financeFixture();
        addTearDown(db.close);
        int requests = 0;
        await tester.pumpWidget(
          testApp(
            Builder(
              builder: (ctx) => FilledButton(
                onPressed: () => importOfdLink(
                  ctx,
                  db,
                  [tax],
                  source: DraftSource.file,
                  reader: (url) async {
                    requests++;
                    return FinanceDraft(
                      merchant: 'Лента',
                      totalMinor: 70000,
                      date: DateTime.now(),
                      source: DraftSource.file,
                      receipt: true,
                    );
                  },
                ),
                child: const Text('Open'),
              ),
            ),
            GlobalKey(),
          ),
        );
        Future<void> tap(String text) async {
          await tester.tap(find.text(text).last);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        await tap('Open');
        expect(find.textContaining('receipt.taxcom.ru'), findsOneWidget);
        expect(find.textContaining('0071'), findsNothing);
        await tap(t.sf.cancel);
        expect(requests, 0);
        await tap('Open');
        await tap(t.sf.ofd_get);
        expect(requests, 1);
        expect(await db.select(db.transactions).get(), isEmpty);
        await tap(t.sf.save);
        expect(await db.select(db.transactions).get(), hasLength(1));
      },
    );
  });
}
