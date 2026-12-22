import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/gmail_sync.dart';
import 'package:monekin/core/services/shocknight/gmail_api.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';
import 'package:monekin/core/services/shocknight/network.dart';

import 'database_fixture.dart';
import 'google_fixture.dart';
import 'memory_vault.dart';
import 'receipt_parser_test.dart' show ofdExample;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDB db;
  late CloudLinks links;
  late FakeGoogle google;
  late MemoryJobs jobs;
  late MemoryVault vault;
  late GmailSync sync;
  late List<http.Request> requests;
  late Map<String, dynamic> Function(Uri) response;
  int failure = 0;
  bool expired = false;
  String? failId;
  String? failMessage;
  String account = 'sf-card';
  http.Response ok(Object data) =>
      http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
  String body(String text) =>
      base64Url.encode(utf8.encode(text)).replaceAll('=', '');
  Map<String, dynamic> metadata(
    String id, {
    String sender = 'billing@ofd.ru',
    bool valid = true,
    String subject = 'Кассовый чек',
  }) => {
    'id': id,
    'labelIds': ['INBOX'],
    'internalDate': DateTime(
      2025,
      12,
      21,
      10,
    ).millisecondsSinceEpoch.toString(),
    'payload': {
      'headers': [
        {'name': 'From', 'value': 'ОФД <$sender>'},
        {'name': 'Subject', 'value': subject},
        {
          'name': 'Authentication-Results',
          'value':
              'mx.google.com; dkim=pass; dmarc=${valid ? 'pass' : 'fail'} (p=reject) header.from=${sender.split('@').last}',
        },
      ],
    },
  };
  Map<String, dynamic> message(String data) => {
    'payload': {
      'mimeType': 'text/plain',
      'body': {'data': body(data)},
    },
  };
  Map<String, dynamic> list(List<String> ids, {String? next}) => {
    'messages': [
      for (final id in ids) {'id': id},
    ],
    'nextPageToken': ?next,
  };
  Map<String, dynamic> history(List<String> ids, String cursor) => {
    'historyId': cursor,
    'history': [
      {
        'messagesAdded': [
          for (final id in ids)
            {
              'message': {'id': id},
            },
        ],
      },
    ],
  };
  String receipt(String id) => ofdExample
      .replaceFirst('0071', id)
      .replaceFirst('09:14:38', '09:${int.parse(id) + 15}:38');
  Map<String, dynamic> fallback(Uri u) {
    final id = u.pathSegments.last;
    if (id == 'messages') return list(['1']);
    if (id == 'history') return history([], '200');
    if (u.queryParameters['format'] == 'metadata') return metadata(id);
    return message(receipt(id));
  }

  Future<String> configure({MailFilter? filter, bool automatic = true}) =>
      sync.configure(
        account: account,
        filter: filter ?? MailFilter(),
        automatic: automatic,
      );
  setUp(() async {
    failure = 0;
    expired = false;
    failId = null;
    failMessage = null;
    db = await financeFixture();
    vault = MemoryVault();
    jobs = MemoryJobs();
    google = FakeGoogle();
    requests = [];
    links = CloudLinks(db, vault: vault, google: google, jobs: jobs);
    response = fallback;
    sync = GmailSync(
      links,
      client: MockClient((request) async {
        requests.add(request);
        final u = request.url;
        expect(u.host, 'gmail.googleapis.com');
        expect(u.scheme, 'https');
        expect(request.followRedirects, isFalse);
        expect(request.method, 'GET');
        expect(request.headers['Authorization'], startsWith('Bearer test-'));
        final id = u.pathSegments.last;
        if (failure != 0 && (failId == null || failId == id)) {
          final status = failure;
          failure = 0;
          return http.Response('error', status);
        }
        if (id == 'profile') {
          return ok({'emailAddress': google.account, 'historyId': '100'});
        }
        if (id == 'history' && expired) {
          expired = false;
          return http.Response('', 404);
        }
        if (id == failMessage && u.queryParameters['format'] == 'full') {
          throw http.ClientException('offline');
        }
        return ok(response(u));
      }),
    );
  });
  tearDown(() async {
    sync.close();
    await db.close();
  });

  test(
    'mailbox review rediscovers an OFD link without storing or contacting it',
    () async {
      final key = await configure();
      const url = 'https://check.ofd.ru/Rec/abc12345678';
      response = (uri) {
        if (uri.queryParameters['format'] == 'metadata') {
          return metadata('1', subject: 'Кассовый чек $url');
        }
        if (uri.queryParameters['format'] == 'full') {
          return message('Чек: $url');
        }
        return fallback(uri);
      };
      final result = await sync.refresh(key, background: true);
      expect(result.review, 1);
      expect(result.imported, 0);
      final entry = (await db.select(db.sfImports).get()).single;
      expect(entry.reason, 'ofd_link');
      expect(entry.payload, isNull);
      expect(entry.subject, isNot(contains('abc12345678')));
      final found = await sync.receiptLinks(entry.id);
      expect(found.links, [Uri.parse(url)]);
      expect(found.account, account);
      expect(
        requests.every((r) => r.url.host == 'gmail.googleapis.com'),
        isTrue,
      );
      expect(await db.select(db.transactions).get(), isEmpty);
      await db.customStatement("UPDATE sf_imports SET state='ignored'");
      await expectLater(
        sync.receiptLinks(entry.id),
        throwsA(isA<ServiceFailure>()),
      );
    },
  );

  test('Account-scoped initial scan and incremental history never reread a saved body', () async {
    final key = await configure(
      filter: MailFilter(
        since: DateTime(2025, 12),
        until: DateTime(2026),
        senders: ['ofd.ru'],
      ),
    );
    expect(jobs.scheduled[key], 30);
    expect(google.grants.every((s) => s == GoogleService.gmail), isTrue);
    expect((await sync.refresh(key)).imported, 1);
    expect((await db.select(db.sfItems).get()).length, 3);
    expect((await db.select(db.transactions).get()).single.valueMinor, -70000);
    expect((await links.link(key))!.cursor, '100');
    final q = requests
        .singleWhere((r) => r.url.path.endsWith('/messages'))
        .url
        .queryParameters['q']!;
    expect(q, contains('from:ofd.ru'));
    expect(q, contains('after:'));
    expect(q, contains('before:'));
    requests.clear();
    response = (u) {
      if (u.path.endsWith('/history')) {
        expect(u.queryParameters['startHistoryId'], '100');
        return history(['1', '2', '2', '3'], '231');
      }
      if (u.path.endsWith('/3')) {
        return metadata(
          '3',
          sender: 'nobody@evil-ofd.ru',
          subject: 'Личное письмо',
        );
      }
      return fallback(u);
    };
    final next = await sync.refresh(key, background: true);
    expect(next.imported, 1);
    expect(next.skipped, 2);
    expect((await links.link(key))!.cursor, '231');
    expect(requests.any((r) => r.url.path.endsWith('/messages')), isFalse);
    expect(
      requests
          .where((r) => r.url.queryParameters['format'] == 'full')
          .map((r) => r.url.pathSegments.last),
      ['2'],
    );
    expect(vault.values.values, unorderedEquals([google.account]));
    expect(
      (await db.select(db.sfImports).get()).every((i) => i.payload == null),
      isTrue,
    );
  });
  test(
    'Page resume preserves pre-scan watermark and permits all history',
    () async {
      response = (u) {
        if (u.path.endsWith('/messages')) {
          expect(u.queryParameters['q'], isNot(contains('after:')));
          return u.queryParameters['pageToken'] == 'abc'
              ? list(['2'])
              : list(['1'], next: 'abc');
        }
        return fallback(u);
      };
      final key = await configure();
      final a = await sync.refresh(key, pageLimit: 1);
      expect(a.more, isTrue);
      expect((await links.link(key))!.cursor, isNull);
      requests.clear();
      final b = await sync.refresh(key);
      expect(b.more, isFalse);
      expect(b.imported, 1);
      expect(requests.first.url.queryParameters['pageToken'], 'abc');
      expect((await links.link(key))!.cursor, '100');
      expect((await links.link(key))!.nextPage, isNull);
    },
  );
  test(
    'Expired history ID triggers a full scan with strong message deduplication',
    () async {
      final key = await configure();
      await sync.refresh(key);
      expired = true;
      final result = await sync.refresh(key);
      expect(result.skipped, 1);
      expect((await db.select(db.transactions).get()).length, 1);
      expect(
        requests.where((r) => r.url.queryParameters['format'] == 'full'),
        hasLength(1),
      );
    },
  );
  test(
    'Loss of connectivity retains progress and a failed message can be retried',
    () async {
      final key = await configure();
      failMessage = '1';
      await expectLater(
        sync.refresh(key),
        throwsA(isA<http.ClientException>()),
      );
      expect((await links.link(key))!.lastError, 'network');
      expect((await links.link(key))!.cursor, isNull);
      final failed = (await db.select(db.sfImports).get()).single;
      expect(failed.state, 'failed');
      failMessage = null;
      expect((await sync.refresh(key, retryId: failed.id)).imported, 1);
      expect((await sync.refresh(key)).imported, 0);
      expect((await db.select(db.transactions).get()).length, 1);
      expect((await links.link(key))!.lastError, isNull);
    },
  );

  test('DMARC alone cannot authorize an unknown receipt sender', () async {
    response = (uri) {
      if (uri.queryParameters['format'] == 'metadata') {
        return metadata('1', sender: 'orders@unknown.example');
      }
      return fallback(uri);
    };
    final result = await sync.refresh(await configure());
    expect(result.review, 1);
    expect(await db.select(db.transactions).get(), isEmpty);
    final sender = MailEnvelope(
      metadata('1', sender: 'orders@unknown.example'),
    );
    expect(sender.authentic, isTrue);
    expect(MailFilter().mayPost(sender), isFalse);
    expect(
      MailFilter(senders: ['orders@unknown.example']).mayPost(sender),
      isTrue,
    );
    expect(
      MailFilter(
        senders: ['orders@unknown.example'],
      ).mayPost(MailEnvelope(metadata('1', sender: 'other@unknown.example'))),
      isFalse,
    );
    expect(
      MailFilter().mayPost(
        MailEnvelope(metadata('1', sender: 'orders@evil-ofd.ru')),
      ),
      isFalse,
    );
    expect(
      MailFilter().mayPost(
        MailEnvelope(metadata('1', sender: 'orders@tickets.ofd.ru')),
      ),
      isTrue,
    );
    expect(
      MailFilter().mayPost(
        MailEnvelope(
          metadata('1', sender: 'orders@tickets.ofd.ru', valid: false),
        ),
      ),
      isFalse,
    );
    final malformed = metadata('1');
    malformed['payload']['headers'].add({
      'name': 'From',
      'value': '<bad@example.test>',
    });
    expect(MailFilter().mayPost(MailEnvelope(malformed)), isFalse);
  });
  test('Untrusted sender, malformed content and unrecognized MIME enter review, no debit', () async {
    response = (u) {
      final id = u.pathSegments.last;
      if (id == 'messages') return list(['1', '2', '3', '4']);
      if (u.queryParameters['format'] == 'metadata') {
        return metadata(id, valid: id != '1');
      }
      return switch (id) {
        '1' => message(ofdExample),
        '2' => message('Подробности на https://example.test/receipt'),
        '3' => message('Лента\nКассовый чек\n21.12.2025\nИТОГО 200'),
        _ => message(
          '{"format":"shocknight.import","version":1,"operations":[{"merchant":"Лента","totalMinor":100,"receipt":true,"date":"2025-12-21"}]}',
        ),
      };
    };
    final result = await sync.refresh(await configure());
    expect(result.review, 4);
    expect(await db.select(db.transactions).get(), isEmpty);
    final imports = await db.select(db.sfImports).get();
    expect(imports.every((e) => e.state == 'review'), isTrue);
    expect(
      imports.any((e) => e.payload?.contains('example.test') ?? false),
      isFalse,
    );
  });
  test('Nested MIME with server-stored JSON attachment and inert HTML alternative', () async {
    response = (u) {
      if (u.path.endsWith('attachments/kY-7')) {
        return {
          'data': body(
            jsonEncode({
              'totalSum': 1234,
              'dateTime': '2025-12-21T09:38:00',
              'operationType': 1,
              'retailPlace': 'Лента',
              'fn': '1234567890123456',
              'fd': 11,
              'fp': 34,
              'items': [
                {'name': 'Молоко', 'sum': 1234},
              ],
            }),
          ),
        };
      }
      if (u.queryParameters['format'] == 'full') {
        return {
          'payload': {
            'mimeType': 'multipart/mixed',
            'parts': [
              {
                'mimeType': 'multipart/alternative',
                'parts': [
                  {
                    'mimeType': 'text/html',
                    'body': {
                      'data': body(
                        '<script>Чек</script><img src="https://unsafe.test/x">',
                      ),
                    },
                  },
                ],
              },
              {
                'mimeType': 'application/json',
                'body': {'attachmentId': 'kY-7', 'size': 400},
              },
            ],
          },
        };
      }
      return fallback(u);
    };
    expect((await sync.refresh(await configure())).imported, 1);
    expect((await db.select(db.sfItems).get()).single.totalMinor, 1234);
  });
  test('Two accounts sharing a receipt produce one debit; revocation forgets the chosen account', () async {
    final k1 = await configure();
    await sync.refresh(k1);
    google.account = 'second@example.test';
    final k2 = await configure(automatic: false);
    expect(k1, isNot(k2));
    expect((await sync.refresh(k2)).skipped, 1);
    expect(await db.select(db.transactions).get(), hasLength(1));
    expect(await db.select(db.sfImports).get(), hasLength(2));
    await links.disconnect(k2, revoke: true);
    expect(google.revokeCalls, ['second@example.test']);
    expect(await links.email(k2), isNull);
    expect(await links.email(k1), 'first@example.test');
    expect(jobs.scheduled.keys, [k1]);
    expect(await db.select(db.transactions).get(), hasLength(1));
  });
  test('A 401 clears just the expired access token. A 403 and revoked session cannot silently advance', () async {
    final key = await configure();
    failure = 401;
    await sync.refresh(key);
    expect(google.cleared, hasLength(1));
    failure = 403;
    await expectLater(sync.refresh(key), throwsA(isA<ServiceFailure>()));
    expect((await links.link(key))!.lastError, 'permission');
    google.authorized = false;
    await expectLater(sync.refresh(key), throwsA(isA<ServiceFailure>()));
    expect((await links.link(key))!.lastError, 'reauthorize');
    expect((await links.link(key))!.cursor, '100');
  });
  test('Background jobs do not interact after disable. Parallel imports cannot both advance', () async {
    final key = await configure(automatic: false);
    final before = google.grants.length;
    await expectLater(
      sync.refresh(key, background: true),
      throwsA(isA<ServiceFailure>()),
    );
    expect(google.grants.length, before);
    await CloudLock(db).run(() async {
      await expectLater(
        sync.refresh(key),
        throwsA(isA<ServiceFailure>().having((e) => e.code, 'code', 'busy')),
      );
    });
    expect((await sync.refresh(key)).imported, 1);
  });
  test(
    'Scope isolation, query injection and unexpected account are rejected',
    () async {
      expect(
        () => MailFilter(senders: ['good.test OR from:foo.test']),
        throwsFormatException,
      );
      final mail = await links.open(GoogleService.gmail, interactive: true);
      await expectLater(
        mail.send(
          Uri.https('www.googleapis.com', '/drive/v3/files'),
          (r) async => 1,
        ),
        throwsA(isA<ServiceFailure>()),
      );
      await expectLater(
        mail.send(
          Uri.parse(
            'https://user@gmail.googleapis.com/gmail/v1/users/me/profile',
          ),
          (r) async => 1,
        ),
        throwsA(isA<ServiceFailure>()),
      );
      final key = await configure();
      google.account = 'another@example.test';
      await expectLater(sync.refresh(key), throwsA(isA<ServiceFailure>()));
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );
}
