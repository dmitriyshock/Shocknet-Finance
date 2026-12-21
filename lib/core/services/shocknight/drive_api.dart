import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:monekin/core/models/imports/draft.dart';

import 'google_access.dart';
import 'network.dart';
import 'protected_file.dart';

typedef DriveVersion = ({
  String id,
  DateTime created,
  int bytes,
  String sha256,
});

class DriveApi {
  DriveApi(this.session, this.client) {
    if (session.service != GoogleService.drive) {
      throw const ServiceFailure('permission');
    }
  }
  final GoogleSession session;
  final http.Client client;
  static const _host = 'www.googleapis.com';
  static const _path = '/drive/v3/files';
  static const _upload = '/upload/drive/v3/files';
  static const _marker = 'shocknet-finance-v1';
  static const _fields = 'id,createdTime,size,sha256Checksum,appProperties';
  static const _timeout = Duration(minutes: 2);
  static final _id = RegExp(r'^[A-Za-z0-9_-]{1,200}$');
  DriveVersion _version(Object? data) {
    if (data is! Map ||
        data['id'] is! String ||
        !_id.hasMatch(data['id'] as String)) {
      throw const ServiceFailure('bad_response');
    }
    final properties = data['appProperties'];
    final size = int.tryParse(data['size'].toString());
    final time = DateTime.tryParse(data['createdTime'].toString());
    if (properties is! Map ||
        properties['format'] != _marker ||
        size == null ||
        size < 53 ||
        size > ProtectedFile.maxSize ||
        time == null) {
      throw const ServiceFailure('integrity');
    }
    final digest = properties['sha256'];
    if (digest is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      throw const ServiceFailure('integrity');
    }
    if (data['sha256Checksum'] != null && digest != data['sha256Checksum']) {
      throw const ServiceFailure('integrity');
    }
    return (
      id: data['id'] as String,
      created: time.toUtc(),
      bytes: size,
      sha256: digest,
    );
  }

  /// The app data folder is private to the OAuth project and the chosen
  /// Google account. Only files marked as this app's backup format are shown.
  Future<List<DriveVersion>> list() async {
    final result = <DriveVersion>[];
    final seen = <String>{};
    String? next;
    do {
      final uri = Uri.https(_host, _path, {
        'spaces': 'appDataFolder',
        'pageSize': '100',
        'orderBy': 'createdTime desc',
        'fields': 'nextPageToken,files($_fields)',
        'q':
            "trashed=false and appProperties has { key='format' and value='$_marker' }",
        'pageToken': ?next,
      });
      final data = await session.send(uri, (q) => requestJson(client, q));
      final files = data['files'];
      if (files is! List) throw const ServiceFailure('bad_response');
      for (final file in files) {
        try {
          result.add(_version(file));
        } on ServiceFailure {
          // A single damaged upload must not hide independent, older backups.
        }
      }
      final token = data['nextPageToken'];
      if (token != null &&
          (token is! String ||
              token.length > 2048 ||
              !seen.add(token) ||
              seen.length > 100)) {
        throw const ServiceFailure('bad_response');
      }
      next = token as String?;
    } while (next != null);
    return result..sort((a, b) => b.created.compareTo(a.created));
  }

  /// Drive's resumable protocol accepts a complete PUT. A broken connection
  /// leaves an incomplete session, never a replacement of an existing backup.
  Future<DriveVersion> create(Uint8List encrypted) async {
    if (!ProtectedFile.supported(encrypted)) {
      throw const ServiceFailure('integrity');
    }
    final digest = digestBytes(encrypted);
    final target = Uri.https(_host, _upload, {
      'uploadType': 'resumable',
      'fields': _fields,
    });
    final location = await session.send(target, (q) async {
      q.headers.addAll({
        'Content-Type': 'application/json; charset=utf-8',
        'X-Upload-Content-Type': 'application/octet-stream',
        'X-Upload-Content-Length': '${encrypted.length}',
      });
      q.bodyBytes = utf8.encode(
        jsonEncode({
          'name':
              'Shocknet-${DateTime.now().toUtc().millisecondsSinceEpoch}.snb',
          'mimeType': 'application/octet-stream',
          'parents': ['appDataFolder'],
          'appProperties': {'format': _marker, 'sha256': digest},
        }),
      );
      final response = await sendChecked(client, q);
      await boundedBytes(
        response.stream,
        65536,
      ).timeout(const Duration(seconds: 35));
      final uri = Uri.tryParse(response.headers['location'] ?? '');
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host != _host ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443 ||
          uri.path != _upload ||
          uri.hasFragment ||
          uri.queryParameters['uploadType'] != 'resumable' ||
          (uri.queryParameters['upload_id'] ?? '').isEmpty) {
        throw const ServiceFailure('untrusted_origin');
      }
      return uri;
    }, method: 'POST');
    final response = await session.send(location, (q) {
      q.headers['Content-Type'] = 'application/octet-stream';
      q.bodyBytes = encrypted;
      return requestJson(client, q, timeout: _timeout);
    }, method: 'PUT');
    final version = _version(response);
    if (version.bytes != encrypted.length || version.sha256 != digest) {
      throw const ServiceFailure('integrity');
    }
    if (response['sha256Checksum'] == null) await download(version);
    return version;
  }

  Future<Uint8List> download(DriveVersion version) async {
    if (!_id.hasMatch(version.id)) throw const ServiceFailure('bad_response');
    final target = Uri.https(_host, '$_path/${version.id}', {'alt': 'media'});
    final data = await session.send(
      target,
      (q) => requestBytes(
        client,
        q,
        limit: ProtectedFile.maxSize,
        timeout: _timeout,
      ),
    );
    if (data.length != version.bytes ||
        !ProtectedFile.supported(data) ||
        digestBytes(data) != version.sha256) {
      throw const ServiceFailure('integrity');
    }
    return data;
  }
}
