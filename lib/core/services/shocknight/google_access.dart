import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:monekin/core/models/imports/draft.dart';

import 'network.dart';

enum GoogleService { gmail, drive }

typedef GoogleGrant = ({String email, String token});
String googleKey(GoogleService service, String account) =>
    '${service.name}:${digestBytes(utf8.encode(account.trim().toLowerCase()))}';

abstract interface class GoogleAccess {
  Future<GoogleGrant> grant(
    GoogleService service, {
    String? email,
    bool interactive = false,
  });
  Future<void> clear(GoogleService service, String token);
  Future<void> revoke(GoogleService service, String email);
}

class AndroidGoogleAccess implements GoogleAccess {
  const AndroidGoogleAccess();
  static const _channel = MethodChannel('com.shocknight.finance/google');

  Future<T?> _call<T>(
    String name,
    GoogleService service,
    Map<String, dynamic> args,
  ) async {
    try {
      return await _channel.invokeMethod<T>(name, {
        'service': service.name,
        ...args,
      });
    } on PlatformException catch (e) {
      throw ServiceFailure(
        const {
              'cancel',
              'google_setup',
              'busy',
              'network',
              'reauthorize',
            }.contains(e.code)
            ? e.code
            : 'google_auth',
      );
    } on MissingPluginException {
      throw const ServiceFailure('google_setup');
    }
  }

  @override
  Future<GoogleGrant> grant(
    GoogleService service, {
    String? email,
    bool interactive = false,
  }) async {
    if (!interactive && email == null) {
      throw const ServiceFailure('reauthorize');
    }
    final response = await _call<Map>('grant', service, {
      'email': email,
      'interactive': interactive,
    });
    final id = response?['email'];
    final value = response?['token'];
    if (id is! String ||
        !id.contains('@') ||
        id.length > 320 ||
        value is! String ||
        value.isEmpty ||
        (email != null && email.toLowerCase() != id.toLowerCase())) {
      throw const ServiceFailure('reauthorize');
    }
    return (email: id, token: value);
  }

  @override
  Future<void> clear(GoogleService service, String token) =>
      _call<void>('clear', service, {'token': token});
  @override
  Future<void> revoke(GoogleService service, String email) =>
      _call<void>('revoke', service, {'email': email});
}

/// Access is specific to one Google account and one purpose. Google Play
/// services refreshes cached credentials. No refresh token is saved in Drift.
final class GoogleSession {
  GoogleSession(this.access, this.service, GoogleGrant grant)
    : email = grant.email,
      _token = grant.token;
  final GoogleAccess access;
  final GoogleService service;
  final String email;
  String _token;
  String get key => googleKey(service, email);

  Future<T> send<T>(
    Uri uri,
    Future<T> Function(http.Request) send, {
    String method = 'GET',
  }) async {
    final trusted = switch (service) {
      GoogleService.gmail =>
        uri.host == 'gmail.googleapis.com' &&
            uri.path.startsWith('/gmail/v1/users/me/'),
      GoogleService.drive =>
        uri.host == 'www.googleapis.com' &&
            (uri.path.startsWith('/drive/v3/files') ||
                uri.path.startsWith('/upload/drive/v3/files')),
    };
    if (!trusted) throw const ServiceFailure('untrusted_origin');
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        return await send(bearerRequest(method, uri, _token));
      } on ServiceFailure catch (e) {
        if (e.status != 401) rethrow;
        if (attempt > 0) throw const ServiceFailure('reauthorize', status: 401);
        await access.clear(service, _token);
        final grant = await access.grant(service, email: email);
        if (googleKey(service, grant.email) != key) {
          throw const ServiceFailure('reauthorize');
        }
        _token = grant.token;
      }
    }
    throw const ServiceFailure('reauthorize');
  }
}

abstract interface class FinanceJobs {
  Future<void> schedule(String key, int minutes);
  Future<void> cancel(String key);
  Future<void> cancelAll();
}

class DeviceJobs implements FinanceJobs {
  const DeviceJobs();
  static const _channel = MethodChannel('com.shocknight.finance/jobs');
  @override
  Future<void> schedule(String key, int minutes) =>
      _channel.invokeMethod<void>('schedule', {'key': key, 'minutes': minutes});
  @override
  Future<void> cancel(String key) => _channel.invokeMethod<void>('cancel', key);
  @override
  Future<void> cancelAll() => _channel.invokeMethod<void>('cancelAll');
}
