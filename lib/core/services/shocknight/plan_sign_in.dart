import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:jose/jose.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import 'network.dart';
import 'secret_vault.dart';

part 'plan_sign_in.g.dart';

const _issuer = 'https://auth.openai.com';
const _resource = 'https://api.openai.com/v1';
const _dynamic = 'dynamic_agent_client';
const _permission = 'chatgpt.tokens.use.direct';
const _scopes =
    'openid profile email offline_access resource.invoke $_permission';
const _callback = '/auth/callback';

String _url64(List<int> data) => base64Url.encode(data).replaceAll('=', '');
String _random() {
  final r = Random.secure();
  return _url64(List.generate(32, (_) => r.nextInt(256)));
}

String pkceChallenge(String verifier) =>
    _url64(sha256.convert(ascii.encode(verifier)).bytes);

@JsonSerializable()
class PlanSession {
  const PlanSession({
    required this.clientId,
    required this.subject,
    this.email,
    this.access,
    this.refresh,
    this.idToken,
    this.expires,
    this.scopes = const [],
    this.acknowledged = false,
  });
  final String clientId, subject;
  final String? email, access, refresh, idToken;
  final DateTime? expires;
  final List<String> scopes;
  final bool acknowledged;

  String get label =>
      '${email ?? subject} · ${clientId.substring(max(0, clientId.length - 6))}';
  bool get signedIn => access != null;
  bool get mayUsePlan =>
      signedIn &&
      scopes.contains(_permission) &&
      scopes.contains('resource.invoke');
  PlanSession withoutTokens() => PlanSession(
    clientId: clientId,
    subject: subject,
    email: email,
    acknowledged: acknowledged,
  );
  factory PlanSession.fromJson(Map<String, dynamic> json) =>
      _$PlanSessionFromJson(json);
  Map<String, dynamic> toJson() => _$PlanSessionToJson(this);
}

class PlanAttempt {
  PlanAttempt(
    this.redirect,
    this.hostId, {
    this.previous,
    this.consent = false,
  }) {
    if (redirect.scheme != 'http' ||
        redirect.host != '127.0.0.1' ||
        redirect.path != _callback ||
        !redirect.hasPort ||
        redirect.hasQuery ||
        redirect.hasFragment ||
        redirect.userInfo.isNotEmpty) {
      throw const ServiceFailure('unsafe_redirect');
    }
  }

  final String verifier = _random(), nonce = _random(), state = _random();
  final Uri redirect;
  final String hostId;
  final PlanSession? previous;
  final bool consent;
  bool _used = false;

  Uri get authorize => Uri.https('auth.openai.com', '/api/accounts/authorize', {
    'client_id': previous?.clientId ?? _dynamic,
    if (previous == null) 'agent_name_hint': 'Shocknight Finance',
    'ext_agent_host_id': hostId,
    if (previous?.idToken != null) 'id_token_hint': previous!.idToken!,
    if (previous?.email != null) 'login_hint': previous!.email!,
    if (consent) 'prompt': 'consent',
    'response_type': 'code',
    'redirect_uri': redirect.toString(),
    'scope': _scopes,
    'resource': _resource,
    'state': state,
    'nonce': nonce,
    'code_challenge_method': 'S256',
    'code_challenge': pkceChallenge(verifier),
  });

  bool matches(Uri url) =>
      url.origin == redirect.origin &&
      url.path == _callback &&
      url.userInfo.isEmpty &&
      !url.hasFragment &&
      url.queryParametersAll['state']?.length == 1 &&
      url.queryParameters['state'] == state;

  Map<String, String> consume(Uri url) {
    if (_used || !matches(url)) throw const ServiceFailure('invalid_callback');
    _used = true;
    final q = url.queryParameters;
    if (q.containsKey('error')) throw const ServiceFailure('access_denied');
    if (url.queryParametersAll.values.any((v) => v.length != 1)) {
      throw const ServiceFailure('invalid_callback');
    }
    final clientId = q['client_id'] ?? previous?.clientId;
    if (clientId == null ||
        clientId == _dynamic ||
        !RegExp(r'^[A-Za-z0-9._-]{1,256}$').hasMatch(clientId) ||
        (previous != null && previous!.clientId != clientId) ||
        (q['code'] ?? '').isEmpty) {
      throw const ServiceFailure('invalid_registration');
    }
    return {
      'grant_type': 'authorization_code',
      'client_id': clientId,
      'code': q['code']!,
      'code_verifier': verifier,
      'redirect_uri': redirect.toString(),
      'resource': _resource,
    };
  }
}

/// Direct OAuth for local open-source clients. No developer API key fallback.
class PlanSignIn {
  PlanSignIn(this._vault, this._client);
  static final instance = PlanSignIn(const DeviceVault(), http.Client());
  final SecretVault _vault;
  final http.Client _client;
  final _pending = <String, Future<PlanSession>>{};
  bool _authorizing = false;
  Completer<Uri>? _browserWait;
  void cancelSignIn() {
    final pending = _browserWait;
    if (pending != null && !pending.isCompleted) pending.complete(Uri());
  }

  static const _accounts = 'openai.accounts', _selected = 'openai.selected';

  Future<String> hostId() async {
    var value = await _vault.read('openai.host');
    if (value == null) {
      value = 'urn:uuid:${const Uuid().v4()}';
      await _vault.put('openai.host', value);
    }
    return value;
  }

  Future<List<PlanSession>> profiles() async {
    final ids = (jsonDecode(await _vault.read(_accounts) ?? '[]') as List)
        .cast<String>();
    final all = <PlanSession>[];
    for (final id in ids) {
      final p = await profile(id);
      if (p != null) all.add(p);
    }
    return all;
  }

  Future<PlanSession?> profile([String? clientId]) async {
    clientId ??= await _vault.read(_selected);
    if (clientId == null) return null;
    final s = await _vault.read('openai.session.$clientId');
    return s == null ? null : PlanSession.fromJson(jsonDecode(s));
  }

  Future<void> _save(PlanSession session) =>
      _vault.put('openai.session.${session.clientId}', jsonEncode(session));

  Future<void> select(String id) async {
    final session = await profile(id);
    if (session == null || !session.signedIn) {
      throw const ServiceFailure('sign_in');
    }
    await _vault.put(_selected, id);
  }

  Future<void> acknowledge(PlanSession session) async {
    final latest = await profile(session.clientId);
    if (latest != null && latest.mayUsePlan) {
      await _save(
        PlanSession.fromJson({...latest.toJson(), 'acknowledged': true}),
      );
    }
  }

  static Future<bool> _browser(Uri authorize) async {
    if (await supportsLaunchMode(LaunchMode.inAppBrowserView)) {
      return launchUrl(authorize, mode: LaunchMode.inAppBrowserView);
    }
    return launchUrl(authorize, mode: LaunchMode.externalApplication);
  }

  Future<PlanSession> signIn({
    PlanSession? previous,
    bool consent = false,
    Future<bool> Function(Uri) openBrowser = _browser,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    if (_authorizing) throw const ServiceFailure('in_progress');
    _authorizing = true;
    HttpServer? server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.idleTimeout = const Duration(seconds: 5);
      final redirect = Uri.parse('http://127.0.0.1:${server.port}$_callback');
      final attempt = PlanAttempt(
        redirect,
        await hostId(),
        previous: previous,
        consent: consent,
      );
      final callback = _browserWait = Completer<Uri>();
      final listener = server.listen(
        (request) async {
          final response = request.response;
          response.headers
            ..contentType = ContentType.text
            ..set('Cache-Control', 'no-store')
            ..set('Referrer-Policy', 'no-referrer')
            ..set('Content-Security-Policy', "default-src 'none'");
          try {
            if (request.method != 'GET' ||
                request.headers.value(HttpHeaders.hostHeader) !=
                    redirect.authority ||
                request.uri.path != _callback ||
                request.uri.hasAuthority ||
                request.uri.query.length > 16384 ||
                callback.isCompleted) {
              response.statusCode = 404;
            } else {
              final url = redirect.replace(query: request.uri.query);
              if (!attempt.matches(url)) {
                response.statusCode = 400;
              } else {
                response.headers.contentType = ContentType(
                  'text',
                  'plain',
                  charset: 'utf-8',
                );
                response.write(
                  'Shocknight Finance · Вернитесь в приложение для завершения входа.',
                );
                callback.complete(url);
              }
            }
          } catch (_) {
            response.statusCode = 400;
          } finally {
            try {
              await response.close();
            } catch (_) {
              /* browser disconnected */
            }
          }
        },
        onError: (Object _) {
          if (!callback.isCompleted) {
            callback.completeError(const ServiceFailure('invalid_callback'));
          }
        },
      );
      try {
        if (!await openBrowser(attempt.authorize)) {
          throw const ServiceFailure('browser');
        }
        final url = await callback.future.timeout(timeout);
        _browserWait = null;
        if (!url.hasScheme) throw const ServiceFailure('cancel');
        return await exchange(attempt, url);
      } finally {
        await listener.cancel();
      }
    } finally {
      _browserWait = null;
      _authorizing = false;
      await server?.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _token(Map<String, String> form) => requestJson(
    _client,
    http.Request('POST', Uri.parse('$_issuer/api/accounts/oauth/token'))
      ..bodyFields = form,
    limit: 131072,
  );

  Future<PlanSession> exchange(PlanAttempt attempt, Uri url) async {
    final form = attempt.consume(url);
    final clientId = form['client_id']!;
    final result = await _token(form);
    final identity = await _validate(
      result['id_token'],
      clientId,
      attempt.nonce,
    );
    final existing = await profile(clientId);
    if ((attempt.previous != null &&
            attempt.previous!.subject != identity.subject) ||
        (existing != null && existing.subject != identity.subject)) {
      throw const ServiceFailure('wrong_identity');
    }
    final session = _credentials(
      result,
      PlanSession(
        clientId: clientId,
        subject: identity.subject!,
        email: identity['email'] as String?,
        acknowledged: existing?.acknowledged ?? false,
      ),
    );
    final ids = (await profiles()).map((p) => p.clientId).toSet()
      ..add(clientId);
    await _save(session);
    await _vault.put(_accounts, jsonEncode(ids.toList()));
    await select(clientId);
    return session;
  }

  Future<JsonWebTokenClaims> _validate(
    Object? token,
    String clientId,
    String nonce,
  ) async {
    if (token is! String || token.length > 32768) {
      throw const ServiceFailure('invalid_identity');
    }
    final jwks = await requestJson(
      _client,
      http.Request('GET', Uri.parse('$_issuer/.well-known/jwks.json')),
      limit: 131072,
    );
    try {
      final keys = JsonWebKeyStore()..addKeySet(JsonWebKeySet.fromJson(jwks));
      final jwt = await JsonWebToken.decodeAndVerify(
        token,
        keys,
        allowedArguments: const ['RS256'],
      );
      final c = jwt.claims;
      if (c
              .validate(issuer: Uri.parse(_issuer), clientId: clientId)
              .isNotEmpty ||
          c['nonce'] != nonce ||
          (c.subject ?? '').isEmpty ||
          ((c.audience!.length > 1 || c['azp'] != null) &&
              c['azp'] != clientId)) {
        throw const ServiceFailure('invalid_identity');
      }
      return c;
    } catch (_) {
      throw const ServiceFailure('invalid_identity');
    }
  }

  PlanSession _credentials(Map<String, dynamic> response, PlanSession base) {
    final access = response['access_token'], duration = response['expires_in'];
    if (access is! String ||
        access.isEmpty ||
        duration is! int ||
        duration < 1 ||
        response['token_type']?.toString().toLowerCase() != 'bearer') {
      throw const ServiceFailure('bad_response');
    }
    return PlanSession(
      clientId: base.clientId,
      subject: base.subject,
      email: base.email,
      access: access,
      refresh: response['refresh_token'] ?? base.refresh,
      idToken: response['id_token'] ?? base.idToken,
      acknowledged: base.acknowledged,
      expires: DateTime.now().toUtc().add(Duration(seconds: duration)),
      scopes: (response['scope'] as String?)?.split(' ') ?? base.scopes,
    );
  }

  Future<PlanSession> active({String? id}) async {
    final session = await profile(id);
    if (session == null || !session.signedIn) {
      throw const ServiceFailure('sign_in');
    }
    if (!session.mayUsePlan) throw const ServiceFailure('plan_permission');
    if (session.expires!.isAfter(
      DateTime.now().add(const Duration(minutes: 2)),
    )) {
      return session;
    }
    final key = session.clientId;
    final updated = await (_pending[key] ??= _renew(session).whenComplete(() {
      _pending.remove(key);
    }));
    if (!updated.mayUsePlan) throw const ServiceFailure('plan_permission');
    return updated;
  }

  Future<PlanSession> _renew(PlanSession session) async {
    if (session.refresh == null) throw const ServiceFailure('sign_in');
    try {
      final value = await _token({
        'grant_type': 'refresh_token',
        'client_id': session.clientId,
        'refresh_token': session.refresh!,
        'resource': _resource,
      });
      final updated = _credentials(value, session);
      if ((await profile(session.clientId))?.refresh != session.refresh) {
        throw const ServiceFailure('sign_in');
      }
      await _save(updated);
      return updated;
    } on ServiceFailure catch (e) {
      if (const {
        'invalid_grant',
        'invalid_refresh_token',
        'token_expired',
        'refresh_token_expired',
        'refresh_token_invalidated',
        'refresh_token_reused',
      }.contains(e.code)) {
        if ((await profile(session.clientId))?.refresh == session.refresh) {
          await _save(session.withoutTokens());
        }
      }
      rethrow;
    }
  }

  Future<bool> signOut(String clientId) async {
    try {
      await _pending[clientId];
    } catch (_) {
      /* still clear local session */
    }
    final session = await profile(clientId);
    if (session == null) return true;
    await _save(session.withoutTokens());
    if (await _vault.read(_selected) == clientId) {
      await _vault.put(_selected, null);
    }
    if (session.refresh == null) return true;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await requestBytes(
          _client,
          http.Request('POST', Uri.parse('$_issuer/api/accounts/oauth/revoke'))
            ..bodyFields = {
              'token': session.refresh!,
              'token_type_hint': 'refresh_token',
              'client_id': clientId,
            },
          timeout: const Duration(seconds: 8),
        );
        return true;
      } on ServiceFailure catch (e) {
        if ((e.status ?? 0) < 500) break;
      } catch (_) {
        // The user can revoke access in ChatGPT settings when offline.
      }
      if (attempt == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
    return false;
  }

  Future<Map<String, String>> models() async {
    final session = await active();
    final list = await requestJson(
      _client,
      bearerRequest('GET', Uri.parse('$_resource/models'), session.access!),
    );
    return {
      for (final model in (list['models'] as List))
        if (model['visibility'] == 'list' && model['slug'] is String)
          model['slug'] as String:
              (model['display_name'] ?? model['slug']) as String,
    };
  }
}
