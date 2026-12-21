import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'network.dart';

/// SNFINBK1 | salt (16) | nonce (12) | ciphertext | GCM tag (16).
/// The identifier commits to the algorithm, KDF parameters and encoding.
/// An untrusted file cannot control the KDF cost or choose a weaker mode.
abstract final class ProtectedFile {
  static const iterations = 600000;
  static const maxSize = 48 * 1024 * 1024;
  static final _id = ascii.encode('SNFINBK1');
  static const _prefix = 36;
  static const _overhead = _prefix + 16;

  static bool supported(Uint8List data) =>
      data.length > _overhead &&
      data.length <= maxSize &&
      _id.indexed.every((e) => data[e.$1] == e.$2);
  static bool validPassword(String password) =>
      password.trim().runes.length >= 12 &&
      password.length <= 512 &&
      utf8.encode(password).length <= 1024;
  static Future<SecretKey> _key(String password, List<int> salt) async {
    if (!validPassword(password)) throw const ServiceFailure('backup_password');
    return Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
  }

  static Future<Uint8List> seal(Uint8List data, String password) {
    if (data.isEmpty || data.length > maxSize - _overhead) {
      throw const ServiceFailure('too_large');
    }
    return Isolate.run(() async {
      final random = Random.secure();
      final salt = List<int>.generate(16, (_) => random.nextInt(256));
      final cipher = AesGcm.with256bits();
      final nonce = cipher.newNonce();
      final header = [..._id, ...salt, ...nonce];
      final key = await _key(password, salt);
      try {
        final box = await cipher.encrypt(
          data,
          secretKey: key,
          nonce: nonce,
          aad: header,
        );
        return (BytesBuilder(copy: false)
              ..add(header)
              ..add(box.cipherText)
              ..add(box.mac.bytes))
            .takeBytes();
      } finally {
        key.destroy();
      }
    });
  }

  static Future<Uint8List> open(Uint8List data, String password) {
    if (!supported(data)) throw const ServiceFailure('integrity');
    return Isolate.run(() async {
      final header = Uint8List.sublistView(data, 0, _prefix);
      final salt = Uint8List.sublistView(data, 8, 24);
      final nonce = Uint8List.sublistView(data, 24, _prefix);
      final content = Uint8List.sublistView(data, _prefix, data.length - 16);
      final tag = Uint8List.sublistView(data, data.length - 16);
      final key = await _key(password, salt);
      try {
        final clear = await AesGcm.with256bits().decrypt(
          SecretBox(content, nonce: nonce, mac: Mac(tag)),
          secretKey: key,
          aad: header,
        );
        return Uint8List.fromList(clear);
      } on SecretBoxAuthenticationError {
        throw const ServiceFailure('backup_password');
      } finally {
        key.destroy();
      }
    });
  }
}
