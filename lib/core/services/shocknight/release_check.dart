import 'package:http/http.dart' as http;

import 'network.dart';

typedef AvailableRelease = ({
  String version,
  bool newer,
  Uri page,
  String? sha256,
});

/// A user-triggered, anonymous metadata request. The browser remains the only
/// download path, so the app has no package installation privileges.
abstract final class ReleaseCheck {
  static const repository = 'dmitriyshock/Shocknet-Finance';
  static const project = 'https://github.com/$repository';
  static const latest = '$project/releases/latest';
  static const _api =
      'https://api.github.com/repos/$repository/releases/latest';

  static List<int> _parse(String value) {
    if (!RegExp(r'^(?:0|[1-9][0-9]{0,7})(?:\.(?:0|[1-9][0-9]{0,7})){2}$')
        .hasMatch(value)) {
      throw const ServiceFailure('release_invalid');
    }
    return value.split('.').map(int.parse).toList();
  }

  static bool newer(String version, String installed) {
    final a = _parse(version), b = _parse(installed);
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }

  static Future<AvailableRelease?> check(
    String installed, {
    http.Client? client,
  }) async {
    final session = client ?? http.Client();
    try {
      final request = http.Request('GET', Uri.parse(_api))
        ..headers.addAll({
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'Shocknet-Finance',
          'X-GitHub-Api-Version': '2022-11-28',
        });
      final data = await requestJson(
        session,
        request,
        limit: 384 * 1024,
        timeout: const Duration(seconds: 12),
      );
      final tag = data['tag_name'];
      if (data['draft'] != false ||
          data['prerelease'] != false ||
          tag is! String ||
          !tag.startsWith('v')) {
        throw const ServiceFailure('release_invalid');
      }
      final version = tag.substring(1);
      final isNew = newer(version, installed);
      final page = Uri.parse('$project/releases/tag/$tag');
      final files = data['assets'];
      if (files is! List || data['html_url'] != page.toString()) {
        throw const ServiceFailure('release_invalid');
      }
      final expected = 'Shocknet-Finance-$version.apk';
      for (final file in files) {
        if (file is! Map ||
            file['state'] != 'uploaded' ||
            file['name'] != expected) {
          continue;
        }
        if (file['browser_download_url'] !=
                '$project/releases/download/$tag/$expected' ||
            file['size'] is! int ||
            (file['size'] as int) <= 0) {
          throw const ServiceFailure('release_invalid');
        }
        final checksum = file['digest'];
        if (checksum != null &&
            (checksum is! String ||
                !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(checksum))) {
          throw const ServiceFailure('release_invalid');
        }
        return (
          version: version,
          newer: isNew,
          page: page,
          sha256: (checksum as String?)?.substring(7),
        );
      }
      return null;
    } on ServiceFailure catch (e) {
      if (e.status == 404) return null;
      rethrow;
    } finally {
      if (client == null) session.close();
    }
  }
}
