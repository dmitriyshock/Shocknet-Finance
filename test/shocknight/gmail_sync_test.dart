import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/database/app_db.dart';
import 'package:monekin/core/database/services/shocknight/analytics_service.dart';
import 'package:monekin/core/database/services/shocknight/cloud_links.dart';
import 'package:monekin/core/database/services/shocknight/gmail_sync.dart';
import 'package:monekin/core/services/shocknight/gmail_api.dart';
import 'package:monekin/core/services/shocknight/google_access.dart';
import 'package:monekin/core/services/shocknight/network.dart';

import 'database_fixture.dart';
import 'google_fixture.dart';
import 'memory_vault.dart';
import 'receipt_blocks_test.dart' show verticalOFD;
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

  Iterable<String> requested(String mode) => requests
      .where((r) => r.url.queryParameters['format'] == mode)
      .map((r) => r.url.pathSegments.last);

  test('Changing only the Gmail job frequency preserves the watermark and last successful refresh', () async {
    final key = await configure();
    await sync.refresh(key);
    final original = await links.link(key);
    await sync.configure(
      key: key,
      account: account,
      filter: MailFilter(),
      minutes: 90,
    );
    final retained = await links.link(key);
    expect(jobs.scheduled[key], 90);
    expect(retained!.lastSuccess, original!.lastSuccess);
    expect(retained.cursor, '100');
    requests.clear();
    await sync.refresh(key);
    expect(requests.map((r) => r.url.pathSegments.last), ['history']);
    await sync.configure(
      key: key,
      account: account,
      filter: MailFilter(senders: ['sender@example.test']),
      automatic: false,
    );
    expect((await links.link(key))!.cursor, isNull);
    expect((await links.link(key))!.lastSuccess, isNull);
    expect(jobs.scheduled.containsKey(key), isFalse);
  });
  test('Stopping a full scan and changing its schedule resumes with the unprocessed message', () async {
    response = (u) => u.path.endsWith('/messages')
        ? list(['1', '2', '3'], next: 'next')
        : fallback(u);
    final key = await configure();
    var stop = false;
    final run = await sync.refresh(
      key,
      shouldStop: () => stop,
      onProgress: (p) => stop = p.imported >= 1,
    );
    expect(run.imported, 1);
    expect(run.more, isTrue);
    final paused = (await links.link(key))!;
    final state = jsonDecode(paused.nextPage!);
    expect(state['scanned'], 1);
    expect(state['anchor'], '100');
    expect(paused.lastError, isNull);
    expect(paused.cursor, isNull);
    await sync.configure(
      key: key,
      account: account,
      filter: MailFilter(),
      automatic: false,
    );
    expect((await links.link(key))!.nextPage, paused.nextPage);
    requests.clear();
    final remainder = await sync.refresh(key, pageLimit: 1);
    expect(remainder.imported, 2);
    expect(remainder.skipped, 0);
    expect(requested('metadata'), ['2', '3']);
    expect(requested('full'), ['2', '3']);
    expect(remainder.more, isTrue);
    expect(jsonDecode((await links.link(key))!.nextPage!)['page'], 'next');
    response = (u) => u.path.endsWith('/messages') ? list(['4']) : fallback(u);
    final last = await sync.refresh(key);
    expect(last.more, isFalse);
    expect((await links.link(key))!.cursor, '100');
    expect((await db.select(db.transactions).get()), hasLength(4));
  });
  for (final change in [false, true]) {
    test(
      'Resume a history page without saving unrelated metadata or skipping new mail, changed = $change',
      () async {
        final key = await configure();
        await sync.refresh(key);
        const unrelated = 'not_receipt_7';
        const personalSubject = 'Контрольный заголовок письма';
        var inserted = false;
        response = (u) {
          if (u.path.endsWith('/history')) {
            return history([if (inserted) '3', unrelated, '2'], '444');
          }
          if (u.path.endsWith('/$unrelated')) {
            return metadata(
              unrelated,
              sender: 'other@example.test',
              subject: personalSubject,
            );
          }
          return fallback(u);
        };
        var stop = false;
        final r = await sync.refresh(
          key,
          shouldStop: () => stop,
          onProgress: (_) => stop = true,
        );
        expect(r.skipped, 1);
        expect(r.more, isTrue);
        final state = (await links.link(key))!;
        expect(state.cursor, '100');
        expect(state.nextPage, isNot(contains('other@example.test')));
        expect(state.nextPage, isNot(contains(unrelated)));
        expect(state.nextPage, isNot(contains(personalSubject)));
        expect(jsonDecode(state.nextPage!)['scanned'], 1);
        expect(await db.select(db.sfImports).get(), hasLength(1));
        requests.clear();
        inserted = change;
        final resume = await sync.refresh(key);
        expect(resume.more, isFalse);
        expect(resume.imported, change ? 2 : 1);
        expect(requested('metadata'), change ? ['3', unrelated, '2'] : ['2']);
        expect(requested('full'), change ? ['3', '2'] : ['2']);
        final latest = (await links.link(key))!;
        expect(latest.cursor, '444');
        expect(latest.nextPage, isNull);
      },
    );
  }

  test('A failed attachment is retried and a successfully examined prefix is not downloaded twice', () async {
    final key = await configure();
    response = (u) =>
        u.path.endsWith('/messages') ? list(['1', '2', '3']) : fallback(u);
    failMessage = '2';
    await expectLater(sync.refresh(key), throwsA(isA<http.ClientException>()));
    final failed = (await links.link(key))!;
    expect(failed.cursor, isNull);
    expect(jsonDecode(failed.nextPage!)['scanned'], 1);
    requests.clear();
    failMessage = null;
    final resume = await sync.refresh(key);
    expect(resume.imported, 2);
    expect(requested('metadata'), ['2', '3']);
    expect(requested('full'), ['2', '3']);
    expect(await db.select(db.transactions).get(), hasLength(3));
    expect((await links.link(key))!.lastError, isNull);
  });
  test('A stopped job does not read Gmail or advance a cursor', () async {
    final key = await configure();
    requests.clear();
    expect((await sync.refresh(key, timeLimit: Duration.zero)).more, isTrue);
    expect(requests, isEmpty);
    expect((await links.link(key))!.cursor, isNull);
    expect((await links.link(key))!.lastSuccess, isNull);
  });
  test(
    'A stale history cursor drops the checkpoint before the fallback scan',
    () async {
      final key = await configure();
      await sync.refresh(key);
      response = (u) => u.path.endsWith('/history')
          ? history(['2', '3'], '333')
          : fallback(u);
      var stop = false;
      expect(
        (await sync.refresh(
          key,
          shouldStop: () => stop,
          onProgress: (_) => stop = true,
        )).more,
        isTrue,
      );
      requests.clear();
      expired = true;
      response = (u) =>
          u.path.endsWith('/messages') ? list(['4']) : fallback(u);
      final retry = await sync.refresh(key);
      expect(retry.imported, 1);
      expect(requested('metadata'), ['4']);
      expect((await links.link(key))!.nextPage, isNull);
      expect(await db.select(db.transactions).get(), hasLength(3));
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
  test('only one complete aligned DMARC result from Gmail can authorize an automatic posting', () {
    const valid =
        'mx.google.com;\r\n\tdkim=pass header.i=@ofd.ru;\r\n\tdmarc=pass (p=reject sp=none) header.from=ofd.ru';
    MailEnvelope mail(
      String auth, {
      String from = 'Чеки <billing@tickets.ofd.ru>',
      bool duplicate = false,
    }) {
      final data = metadata('1');
      final headers = data['payload']['headers'] as List;
      headers[0]['value'] = from;
      headers[2]['value'] = auth;
      if (duplicate) {
        headers.add({'name': 'authentication-results', 'value': valid});
      }
      return MailEnvelope(data);
    }

    final filter = MailFilter();
    expect(filter.mayPost(mail(valid)), isTrue);
    expect(
      filter.mayPost(
        mail(
          'mx.google.com; DMARC = PASS (p=reject (policy)) header.from=OFD.RU',
        ),
      ),
      isTrue,
    );
    for (final envelope in [
      mail(valid, duplicate: true),
      mail(valid, from: 'person@example.org, Billing <billing@ofd.ru>'),
      mail(valid, from: 'billing@of\u200bd.ru'),
      mail('mx.google.com; dkim=pass ( dmarc=pass header.from=ofd.ru )'),
      mail(
        'mx.google.com; dkim=pass reason="; dmarc=pass header.from=ofd.ru "',
      ),
      mail('mx.google.com; dmarc=pass header.from=ru'),
      mail(
        'mx.google.com; dmarc=pass header.from=ofd.ru header.from=elsewhere.test',
      ),
      mail(
        'mx.google.com; dmarc=pass ( header.from=ofd.ru ) header.from=example.org',
      ),
      mail(
        'mx.google.com; dmarc=pass header.from=ofd.ru; dmarc=fail header.from=ofd.ru',
      ),
      mail('mx.google.com; dmarc=pass header.from=ofd.ru/anything'),
      mail('mx.google.com; dmarc=pass header.from=ofd.ru (unclosed'),
      mail('mx.google.com; dmarc=pass header.from=ofd.ru\nOther-Header: value'),
    ]) {
      expect(filter.mayPost(envelope), isFalse);
      expect(filter.accepts(envelope), isTrue);
    }
  });

  test(
    'two fiscal documents in one body remain unposted even with equal totals',
    () async {
      response = (uri) {
        if (uri.queryParameters['format'] != 'full') return fallback(uri);
        return message('$ofdExample\nФД: 13\nФП 000123\nИтого 700,00');
      };
      final result = await sync.refresh(await configure());
      expect(result.review, 1);
      expect(await db.select(db.transactions).get(), isEmpty);
      final queued = await db.select(db.sfImports).getSingle();
      expect(queued.state, 'review');
      expect(queued.reason, 'multiple_receipts');
      expect(queued.payload, isNull);
    },
  );

  test(
    'a valid alternative cannot hide conflicts reported by other message parts',
    () async {
      response = (uri) {
        if (uri.queryParameters['format'] != 'full') return fallback(uri);
        return {
          'payload': {
            'mimeType': 'multipart/alternative',
            'parts': [
              message(ofdExample)['payload'],
              {
                'mimeType': 'text/html',
                'body': {'data': body('<div>$ofdExample</div><p>ФД: 17</p>')},
              },
            ],
          },
        };
      };
      final result = await sync.refresh(await configure());
      expect(result.review, 1);
      expect(await db.select(db.transactions).get(), isEmpty);
    },
  );

  test('conflicting receipt identity is retained for review without automatic debit', () async {
    response = (uri) {
      if (uri.queryParameters['format'] == 'metadata') {
        final data = metadata('1');
        data['payload']['headers'].add({
          'name': 'Authentication-Results',
          'value': 'mx.google.com; dmarc=fail header.from=ofd.ru',
        });
        return data;
      }
      return fallback(uri);
    };
    final result = await sync.refresh(await configure());
    expect(result.review, 1);
    expect(await db.select(db.transactions).get(), isEmpty);
    final queued = await db.select(db.sfImports).getSingle();
    expect(queued.state, 'review');
    expect(queued.payload, isNotNull);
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
  Map<String, dynamic> summary() => {
    'totalSum': 12500,
    'dateTime': '2025-12-21T09:38:00',
    'operationType': 1,
    'retailPlace': 'Лента',
    'fn': '1234567890123456',
    'fd': 11,
    'fp': 34,
  };
  const milk =
      'Кассовый чек\nЛента\n21.12.2025 09:38\nМолоко 100,00\nЧай 25,00\nИтого 125,00';
  void multipart(List<Object> alternatives) {
    response = (u) {
      if (u.queryParameters['format'] != 'full') return fallback(u);
      return {
        'payload': {
          'mimeType': 'multipart/mixed',
          'parts': [
            for (final part in alternatives)
              {
                'mimeType': part is String
                    ? (part.startsWith('<') ? 'text/html' : 'text/plain')
                    : 'application/json',
                'body': {
                  'data': body(part is String ? part : jsonEncode(part)),
                },
              },
          ],
        },
      };
    };
  }

  String productLetter(String header) =>
      'Кассовый чек\n$header\n'
      'Магнит на холодильник 45,00\nИтого: 45,00 ₽\n'
      'ФН 1234567890123456 ФД 5041 ФП 0001079';

  test('an authenticated letter uses the real seller and the fiscal time instead of the order', () async {
    multipart([
      productLetter(
        'Дата заказа 20.12.2025 09:14\nПродавец:\nООО «Мой дом»\n'
        'Дата расчёта: 21.12.25\nВремя: 12:31:52',
      ),
    ]);
    final result = await sync.refresh(await configure());
    expect((result.imported, result.review), (1, 0));
    final saved = await db.select(db.transactions).getSingle();
    expect(saved.date, DateTime(2025, 12, 21, 12, 31, 52));
    expect(saved.valueMinor, -4500);
    expect(
      (await db.select(db.sfReceipts).getSingle()).merchant,
      'ООО «Мой дом»',
    );
    expect(
      (await db.select(db.sfItems).getSingle()).name,
      'Магнит на холодильник',
    );
    final report = await AnalyticsService(db).report(
      ReportWindow.forDate(DateTime(2025, 12, 20), WindowUnit.day),
      now: DateTime(2025, 12, 22),
    );
    expect(report.expense, 0);
  });

  for (final (label, header) in [
    ('a brand mentioned only in a product', 'Дата чека: 21.12.2025 12:31'),
    (
      'a delivery date with no payment date',
      'Лента\nДата доставки: 21.12.2025 12:31',
    ),
    (
      'conflicting fiscal timestamps',
      'Лента\nДата чека: 21.12.2025 12:31\nДата расчёта: 21.12.2025 18:31',
    ),
    (
      'hidden characters between digits',
      'Лента\nДата чека: 21.12.2025 12:31\nФН 1234567890\u200b123456',
    ),
  ]) {
    test('a trusted letter with $label stays in review', () async {
      multipart([productLetter(header)]);
      final result = await sync.refresh(await configure());
      expect((result.imported, result.review), (0, 1));
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(await db.select(db.sfReceipts).get(), isEmpty);
      expect(await db.select(db.sfItems).get(), isEmpty);
      expect((await db.select(db.sfImports).getSingle()).state, 'review');
    });
  }
  test(
    'a valid alternative cannot hide digits altered by markup in another part',
    () async {
      multipart([
        summary(),
        '<div>Кассовый чек</div><p>Лента</p><p>Дата: 21.12.2025 09:38</p><p>Итого: 12&#8203;5,00</p>',
      ]);
      final result = await sync.refresh(await configure());
      expect((result.imported, result.review), (0, 1));
      expect(await db.select(db.transactions).get(), isEmpty);
      expect((await db.select(db.sfImports).getSingle()).state, 'review');
    },
  );
  test('a vertical OFD letter posts one transaction, exactly two goods and two category amounts', () async {
    multipart([verticalOFD]);
    final result = await sync.refresh(await configure());
    expect(result.imported, 1);
    expect(result.review, 0);
    expect((await db.select(db.transactions).get()).single.valueMinor, -86900);
    final ticket = (await db.select(db.sfReceipts).get()).single;
    expect(ticket.totalMinor, 86900);
    expect(ticket.discountMinor, 0);
    final items = await db.select(db.sfItems).get();
    expect(items.map((e) => e.totalMinor), unorderedEquals([70000, 16900]));
    expect(items.map((e) => e.categoryId), unorderedEquals(['2_4', '6_6']));
    expect(items.singleWhere((e) => e.totalMinor == 70000).discountMinor, 4950);
    final report = await AnalyticsService(db).report(
      ReportWindow.forDate(DateTime(2025, 12, 21), WindowUnit.day),
      now: DateTime(2025, 12, 22),
    );
    expect(report.expense, 86900);
    expect(report.categoryTotals.map((e) => e.minor), [70000, 16900]);
  });
  test(
    'a damaged item block stays in review without an automatic debit',
    () async {
      multipart([verticalOFD.replaceFirst('Сумма со скидкой: 700,00 ₽', '')]);
      final result = await sync.refresh(await configure());
      expect(result.review, 1);
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(await db.select(db.sfItems).get(), isEmpty);
    },
  );
  test('A fiscal summary and its matching HTML receipt contribute one itemized expense', () async {
    multipart(['<div>${milk.replaceAll('\n', '<br>')}</div>', summary()]);
    final key = await configure();
    final result = await sync.refresh(key);
    expect(result.imported, 1);
    expect(result.review, 0);
    expect((await db.select(db.transactions).get()).single.valueMinor, -12500);
    final ticket = (await db.select(db.sfReceipts).get()).single;
    expect(ticket.fn, '1234567890123456');
    expect(ticket.fd, '11');
    final items = await db.select(db.sfItems).get();
    expect(items.map((e) => e.totalMinor), unorderedEquals([10000, 2500]));
    expect(items.every((e) => e.receiptId == ticket.id), isTrue);
  });
  test(
    'Zero padded IDs, repeated lines and changed item order are compatible',
    () async {
      final basket = [
        {'name': 'Молоко', 'sum': 5000},
        {'name': 'Чай', 'sum': 2500},
        {'name': 'Молоко', 'sum': 5000},
      ];
      multipart([
        {...summary(), 'items': basket},
        {
          ...summary(),
          'fd': '0011',
          'fp': '00034',
          'items': basket.reversed.toList(),
        },
        milk.replaceFirst('Молоко 100,00', 'Молоко 50,00\nМолоко 50,00'),
      ]);
      final result = await sync.refresh(await configure());
      expect(result.imported, 1);
      expect(await db.select(db.sfItems).get(), hasLength(3));
    },
  );
  test(
    'Day-only and accurate timestamps merge only for the same fiscal document',
    () async {
      multipart([
        {...summary(), 'dateTime': '2025-12-21'},
        '$milk\nФН № 1234567890123456 ФД: 011 ФПД: 00034',
      ]);
      final result = await sync.refresh(await configure());
      expect(result.imported, 1);
      expect(
        (await db.select(db.transactions).get()).single.date,
        DateTime(2025, 12, 21, 9, 38),
      );
      expect(await db.select(db.sfItems).get(), hasLength(2));
    },
  );
  for (final (label, parts) in <(String, List<Object>)>[
    (
      'unknown clock time',
      [
        {...summary(), 'dateTime': '2025-12-21'},
        milk,
      ],
    ),
    (
      'other payment method',
      [
        {...summary(), 'cashTotalSum': 12500},
        '$milk\nОплата картой 125,00',
      ],
    ),
    (
      'same amount but incompatible quantities',
      [
        {
          ...summary(),
          'items': [
            {'name': 'Молоко', 'sum': 12500, 'quantity': 2},
          ],
        },
        {
          ...summary(),
          'items': [
            {'name': 'Молоко', 'sum': 12500, 'quantity': 1},
          ],
        },
      ],
    ),
    ('other seller', [summary(), milk.replaceFirst('Лента', 'Магнит')]),
    ('conflicting partial FD', [summary(), '$milk\nФД: 0012']),
    ('other day', [summary(), milk.replaceFirst('21.12', '20.12')]),
    ('other time', [summary(), milk.replaceFirst('09:38', '09:50')]),
    (
      'other discount',
      [
        {...summary(), 'discountSum': 100},
        {...summary(), 'discountSum': 250},
      ],
    ),
    (
      'different goods with equal total',
      [summary(), milk, milk.replaceFirst('Чай', 'Сок')],
    ),
    (
      'same names with other values',
      [
        summary(),
        milk,
        milk.replaceFirst('100,00', '110,00').replaceFirst('25,00', '15,00'),
      ],
    ),
    (
      'mismatched lines',
      [summary(), milk.replaceFirst('Чай 25,00', 'Чай 21,00')],
    ),
    ('different amounts', [summary(), milk.replaceFirst('125,00', '124,00')]),
    (
      'multiple receipts in one attachment',
      [
        [summary(), summary()],
      ],
    ),
    (
      'conflict invisible in best match',
      [
        summary(),
        {...summary(), 'userInn': '1234567890'},
        {...summary(), 'userInn': '1234567891'},
      ],
    ),
  ]) {
    test('Gmail requires review and no debit for $label', () async {
      multipart(parts);
      final result = await sync.refresh(await configure());
      expect(result.review, 1);
      expect(result.imported, 0);
      expect((await db.select(db.sfImports).get()).single.state, 'review');
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(await db.select(db.sfItems).get(), isEmpty);
    });
  }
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
