import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/release_check.dart';

void main() {
  const url = ReleaseCheck.project;
  const apk = 'Shocknet-Finance-1.10.0.apk';
  final digest = 'a' * 64;
  final file = {
    'name': apk,
    'state': 'uploaded',
    'size': 42000000,
    'browser_download_url': '$url/releases/download/v1.10.0/$apk',
    'digest': 'sha256:$digest',
  };
  final release = {
    'draft': false,
    'prerelease': false,
    'tag_name': 'v1.10.0',
    'html_url': '$url/releases/tag/v1.10.0',
    'assets': [file],
  };
  Future<AvailableRelease?> check(
    Map<String, dynamic> data, {
    int status = 200,
  }) => ReleaseCheck.check(
    '1.9.9',
    client: MockClient((request) async {
      expect(
        request.url.toString(),
        'https://api.github.com/repos/dmitriyshock/Shocknet-Finance/releases/latest',
      );
      expect(request.method, 'GET');
      expect(request.followRedirects, isFalse);
      expect(request.body, isEmpty);
      expect(
        request.headers.keys.map((e) => e.toLowerCase()),
        isNot(contains('authorization')),
      );
      return http.Response(jsonEncode(data), status);
    }),
  );
  test('numeric version ordering, stable tag and canonical URL', () async {
    final response = await check(release);
    expect(response?.version, '1.10.0');
    expect(response?.page.toString(), release['html_url']);
    expect(response?.sha256, digest);
    expect(response?.newer, isTrue);
    expect(ReleaseCheck.newer('1.0.0', '1.0.0'), isFalse);
    expect(ReleaseCheck.newer('1.0.2', '2.1.1'), isFalse);
    expect(ReleaseCheck.newer('1.0.10', '1.0.2'), isTrue);
  });
  test('no release or no APK is not an update', () async {
    expect(await check({}, status: 404), isNull);
    expect(await check({...release, 'assets': []}), isNull);
    expect(
      await check({
        ...release,
        'assets': [
          {...file, 'state': 'starter'},
        ],
      }),
      isNull,
    );
  });
  test('rejects redirects, malformed metadata, unrelated hosts, previews and limits', () async {
    for (final data in [
      {...release, 'prerelease': true},
      {...release, 'draft': true},
      {...release, 'html_url': 'https://example.org/'},
      {...release, 'tag_name': 'v1.10.0-rc'},
      {...release, 'tag_name': 'v1.0.0?next=1'},
      {
        ...release,
        'assets': [
          {...file, 'browser_download_url': 'https://example.org/$apk'},
        ],
      },
      {
        ...release,
        'assets': [
          {...file, 'digest': 'invalid'},
        ],
      },
    ]) {
      await expectLater(check(data), throwsA(isA<ServiceFailure>()));
    }
    for (final status in [302, 429, 503]) {
      await expectLater(
        check({}, status: status),
        throwsA(
          isA<ServiceFailure>().having((e) => e.status, 'status', status),
        ),
      );
    }
  });
}
