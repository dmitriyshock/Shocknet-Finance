import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose/jose.dart';
import 'package:monekin/core/services/shocknight/network.dart';
import 'package:monekin/core/services/shocknight/plan_sign_in.dart';

import 'memory_vault.dart';

void main() {
  const grant =
      'openid offline_access resource.invoke chatgpt.tokens.use.direct';
  final redirect = Uri.parse('http://127.0.0.1:1455/auth/callback');
  const stored = PlanSession(clientId: 'oaiapp_local', subject: 'subject');
  final denied = throwsA(isA<ServiceFailure>());
  test('PKCE matches RFC 7636 and binds an individually generated state', () {
    expect(
      pkceChallenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
      'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
    );
    final p = PlanAttempt(redirect, 'host');
    final q = p.authorize.queryParameters;
    expect(q['code_challenge_method'], 'S256');
    expect(q['client_id'], 'dynamic_agent_client');
    expect(q['agent_name_hint'], 'Shocknight Finance');
    expect(q['code_challenge'], pkceChallenge(p.verifier));
    expect(q['state'], isNot(PlanAttempt(redirect, 'host').state));
    expect(q['scope'], contains('chatgpt.tokens.use.direct'));
    expect(p.authorize.host, 'auth.openai.com');
    expect(
      () =>
          PlanAttempt(Uri.parse('http://localhost:1455/auth/callback'), 'host'),
      denied,
    );
    expect(
      () => p.consume(redirect.replace(query: 'state=wrong&code=x')),
      denied,
    );
    expect(
      () => p.consume(redirect.replace(query: 'state=${p.state}&code=x')),
      denied,
    );
  });

  test(
    'refuses denied consent, repeated callbacks and swapped registration',
    () {
      for (final params in [
        'error=access_denied',
        'code=1&client_id=swapped',
        'code=a&code=b',
      ]) {
        final p = PlanAttempt(redirect, 'h', previous: stored);
        expect(
          p.authorize.queryParameters.containsKey('agent_name_hint'),
          isFalse,
        );
        expect(
          () => p.consume(redirect.replace(query: 'state=${p.state}&$params')),
          denied,
        );
      }
      final p = PlanAttempt(redirect, 'host', previous: stored);
      final url = redirect.replace(query: 'state=${p.state}&code=x');
      expect(p.consume(url)['client_id'], stored.clientId);
      expect(() => p.consume(url), denied);
    },
  );

  final key = JsonWebKey.generate('RS256', keyBitLength: 2048);
  String idToken(
    String nonce, {
    String aud = 'oaiapp_local',
    String sub = 'subject',
    int expires = 600,
  }) {
    return (JsonWebSignatureBuilder()
          ..jsonContent = {
            'iss': 'https://auth.openai.com',
            'nonce': nonce,
            'sub': sub,
            'aud': aud,
            'email': 'test@example.invalid',
            'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + expires,
          }
          ..addRecipient(key, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();
  }

  test(
    'real loopback, locally signed OIDC token, model visibility and logout',
    () async {
      final vault = MemoryVault();
      late String nonce;
      var revoked = false;
      final service = PlanSignIn(
        vault,
        MockClient((request) async {
          expect(request.followRedirects, isFalse);
          switch (request.url.path) {
            case '/api/accounts/oauth/token':
              expect(request.bodyFields['client_id'], stored.clientId);
              expect(request.bodyFields['grant_type'], 'authorization_code');
              expect(
                request.bodyFields['resource'],
                'https://api.openai.com/v1',
              );
              expect(request.bodyFields.containsKey('client_secret'), isFalse);
              return http.Response(
                jsonEncode({
                  'id_token': idToken(nonce),
                  'access_token': 'local',
                  'refresh_token': 'renew',
                  'expires_in': 3600,
                  'token_type': 'bearer',
                  'scope': grant,
                }),
                200,
              );
            case '/.well-known/jwks.json':
              return http.Response(
                jsonEncode({
                  'keys': [key.toJson()],
                }),
                200,
              );
            case '/v1/models':
              expect(request.headers['Authorization'], 'Bearer local');
              return http.Response(
                jsonEncode({
                  'models': [
                    {
                      'visibility': 'list',
                      'slug': 'shown',
                      'display_name': 'Shown',
                    },
                    {'visibility': 'hide', 'slug': 'hidden'},
                  ],
                }),
                200,
              );
            case '/api/accounts/oauth/revoke':
              expect(request.bodyFields['token'], 'renew');
              revoked = true;
              return http.Response('', 200);
            default:
              fail('Unexpected service');
          }
        }),
      );
      final host = await service.hostId();
      expect(host, startsWith('urn:uuid:'));
      final session = await service.signIn(
        openBrowser: (url) async {
          final query = url.queryParameters;
          nonce = query['nonce']!;
          final local = Uri.parse(query['redirect_uri']!);
          expect(local.host, '127.0.0.1');
          final client = HttpClient()..findProxy = (_) => 'DIRECT';
          try {
            for (final state in ['invalid', query['state']!]) {
              final request = await client.getUrl(
                local.replace(
                  queryParameters: {
                    'state': state,
                    'code': 'valid',
                    'client_id': stored.clientId,
                  },
                ),
              );
              final reply = await request.close();
              await reply.drain<void>();
              expect(reply.statusCode, state == 'invalid' ? 400 : 200);
            }
          } finally {
            client.close(force: true);
          }
          return true;
        },
        timeout: const Duration(seconds: 3),
      );
      expect(session.mayUsePlan, isTrue);
      expect(await service.models(), {'shown': 'Shown'});
      expect((await service.profiles()).single.subject, 'subject');
      expect(await service.signOut(stored.clientId), isTrue);
      expect(revoked, isTrue);
      expect((await service.profile(stored.clientId))!.signedIn, isFalse);
      expect(await service.profile(), isNull);
      expect(await service.hostId(), host);
      expect(vault.values.values.join(), isNot(contains('renew')));
    },
  );

  test(
    'wrong nonce, audience, identity and expiry cannot replace an account',
    () async {
      final vault = MemoryVault();
      for (final fault in ['nonce', 'aud', 'sub', 'exp']) {
        final p = PlanAttempt(redirect, 'host', previous: stored);
        final service = PlanSignIn(
          vault,
          MockClient(
            (request) async => http.Response(
              jsonEncode(
                request.method == 'GET'
                    ? {
                        'keys': [key.toJson()],
                      }
                    : {
                        'id_token': idToken(
                          fault == 'nonce' ? 'bad' : p.nonce,
                          aud: fault == 'aud' ? 'bad' : stored.clientId,
                          sub: fault == 'sub' ? 'bad' : stored.subject,
                          expires: fault == 'exp' ? -100 : 600,
                        ),
                        'access_token': 'access',
                        'token_type': 'Bearer',
                        'expires_in': 3600,
                        'scope': grant,
                      },
              ),
              200,
            ),
          ),
        );
        await expectLater(
          service.exchange(
            p,
            redirect.replace(query: 'state=${p.state}&code=x'),
          ),
          denied,
        );
        expect(await service.profiles(), isEmpty);
      }
    },
  );

  test('identity alone never starts a model request', () async {
    final vault = MemoryVault();
    await vault.put('openai.selected', stored.clientId);
    await vault.put(
      'openai.session.${stored.clientId}',
      jsonEncode({
        ...stored.toJson(),
        'access': 'access',
        'scopes': ['openid'],
      }),
    );
    final service = PlanSignIn(
      vault,
      MockClient((_) async => fail('No model request allowed')),
    );
    await expectLater(service.models(), denied);
  });

  test('one rotating refresh for concurrent callers, temporary errors preserve credentials', () async {
    final vault = MemoryVault();
    await vault.put('openai.selected', stored.clientId);
    Future<void> expire() => vault.put(
      'openai.session.${stored.clientId}',
      jsonEncode({
        ...stored.toJson(),
        'access': 'old',
        'refresh': 'one',
        'scopes': grant.split(' '),
        'expires': DateTime(2020).toIso8601String(),
      }),
    );
    await expire();
    int requests = 0, status = 200;
    final service = PlanSignIn(
      vault,
      MockClient((request) async {
        requests++;
        expect(request.bodyFields['grant_type'], 'refresh_token');
        expect(request.bodyFields['refresh_token'], 'one');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return http.Response(
          jsonEncode(
            status == 200
                ? {
                    'access_token': 'new',
                    'refresh_token': 'two',
                    'expires_in': 3600,
                    'token_type': 'bearer',
                  }
                : {'error': status == 400 ? 'invalid_grant' : 'temporary'},
          ),
          status,
        );
      }),
    );
    final renewed = await Future.wait([service.active(), service.active()]);
    expect(renewed.last.refresh, 'two');
    expect(requests, 1);
    await expire();
    status = 503;
    await expectLater(service.active(), denied);
    expect((await service.profile())!.refresh, 'one');
    status = 400;
    await expectLater(service.active(), denied);
    expect((await service.profile())!.signedIn, isFalse);
  });
  test('large responses and untrusted hosts fail safely', () async {
    await expectLater(
      boundedBytes(
        Stream.fromIterable([
          [1, 2],
          [3],
        ]),
        2,
      ),
      denied,
    );
    expect(
      () => bearerRequest(
        'GET',
        Uri.parse('https://api.openai.com.example.net/'),
        'local',
      ),
      denied,
    );
    final error = ServiceFailure.fromHttp(
      429,
      utf8.encode(
        '{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"personal"}}',
      ),
      'req-local',
    );
    expect(error.status, 429);
    expect(error.toString(), isNot(contains('personal')));
  });
}
