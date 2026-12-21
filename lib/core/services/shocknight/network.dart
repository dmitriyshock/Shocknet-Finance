import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Deliberately never stores a response body, a URL, a token or a user prompt.
final class ServiceFailure implements Exception {
  const ServiceFailure(
    this.code, {
    this.status,
    this.requestId,
    this.parameter,
  });
  final String code;
  final int? status;
  final String? requestId;
  final String? parameter;

  @override
  String toString() => 'ServiceFailure($code, $status)';

  factory ServiceFailure.fromHttp(int status, List<int> data, String? id) {
    Object? code;
    Object? parameter;
    try {
      final result = jsonDecode(utf8.decode(data));
      if (result is Map) {
        final error = result['error'];
        code = error is Map ? error['code'] : error;
        if (error is Map) parameter = error['param'];
      }
    } on FormatException {
      // Proxies and rate limiters may return HTML or an empty response.
    }
    String? identifier(Object? v) =>
        v is String && RegExp(r'^[A-Za-z0-9._-]{1,120}$').hasMatch(v)
        ? v
        : null;
    return ServiceFailure(
      identifier(code) ?? 'http',
      status: status,
      requestId: identifier(id),
      parameter: identifier(parameter),
    );
  }
}

Future<Uint8List> boundedBytes(Stream<List<int>> stream, int limit) async {
  final bytes = BytesBuilder(copy: false);
  await for (final part in stream) {
    if (part.length > limit - bytes.length) {
      throw const ServiceFailure('too_large');
    }
    bytes.add(part);
  }
  return bytes.takeBytes();
}

Future<http.StreamedResponse> sendChecked(
  http.Client client,
  http.BaseRequest request, {
  Duration timeout = const Duration(seconds: 35),
}) async {
  // A token must never follow a redirect, even to another Google service.
  request.followRedirects = false;
  final result = await client.send(request).timeout(timeout);
  if (result.statusCode < 200 || result.statusCode >= 300) {
    Uint8List? error;
    try {
      error = await boundedBytes(result.stream, 65536).timeout(timeout);
    } on ServiceFailure {
      // Retain the HTTP status even when a server returns a huge error page.
    }
    throw ServiceFailure.fromHttp(
      result.statusCode,
      error ?? const [],
      result.headers['x-request-id'],
    );
  }
  return result;
}

Future<Uint8List> requestBytes(
  http.Client client,
  http.BaseRequest request, {
  int limit = 2 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 35),
}) async {
  final result = await sendChecked(client, request, timeout: timeout);
  return boundedBytes(result.stream, limit).timeout(timeout);
}

Future<Map<String, dynamic>> requestJson(
  http.Client client,
  http.BaseRequest request, {
  int limit = 2 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 35),
}) async {
  final value = jsonDecode(
    utf8.decode(
      await requestBytes(client, request, limit: limit, timeout: timeout),
    ),
  );
  if (value is! Map<String, dynamic>) {
    throw const ServiceFailure('bad_response');
  }
  return value;
}

http.Request bearerRequest(String method, Uri uri, String token) {
  if (uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443 ||
      !const {
        'api.openai.com',
        'api.groq.com',
        'gmail.googleapis.com',
        'www.googleapis.com',
      }.contains(uri.host)) {
    throw const ServiceFailure('untrusted_origin');
  }
  return http.Request(method, uri)..headers['Authorization'] = 'Bearer $token';
}
