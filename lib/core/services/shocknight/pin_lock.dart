import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/helpers.dart' show constantTimeBytesEquality;

import 'secret_vault.dart';

typedef PinResult = ({bool accepted, int waitSeconds});

/// This is an application lock, not the encryption password for a portable
/// backup. The salt, verifier and retry state share one authenticated vault slot.
class PinLock {
  PinLock(this._vault, {DateTime Function()? clock})
    : _now = clock ?? DateTime.now;
  static final device = PinLock(const DeviceVault());
  static const _slot = 'security.pin.v1';
  final SecretVault _vault;
  final DateTime Function() _now;
  bool _busy = false;

  static bool valid(String input) => RegExp(r'^[0-9]{6}$').hasMatch(input);
  Future<bool> configured() async => await _vault.read(_slot) != null;

  static Future<List<int>> _derive(String pin, List<int> salt) =>
      Isolate.run(() async {
        final kdf = Pbkdf2(
          macAlgorithm: Hmac.sha256(),
          iterations: 600000,
          bits: 256,
        );
        final key = await kdf.deriveKey(
          secretKey: SecretKey(ascii.encode(pin)),
          nonce: salt,
        );
        return key.extractBytes();
      });

  Future<T> _serial<T>(Future<T> Function() task) async {
    if (_busy) throw StateError('pin_busy');
    _busy = true;
    try {
      return await task();
    } finally {
      _busy = false;
    }
  }

  /// Only called by the security settings after authenticating the active lock.
  Future<void> set(String pin) => _serial(() async {
    if (!valid(pin)) throw const FormatException('pin');
    final rng = Random.secure();
    final salt = List.generate(16, (_) => rng.nextInt(256));
    final verifier = await _derive(pin, salt);
    await _vault.put(
      _slot,
      jsonEncode({
        'version': 1,
        'salt': base64Encode(salt),
        'verifier': base64Encode(verifier),
        'failed': 0,
        'resume': 0,
      }),
    );
  });
  Future<void> remove() => _serial(() => _vault.put(_slot, null));

  static int delay(int failed) =>
      failed < 5 ? 0 : min(1800, 30 * (1 << (failed - 5).clamp(0, 6)));

  Future<PinResult> verify(String input) => _serial(() async {
    final encoded = await _vault.read(_slot);
    if (encoded == null || !valid(input)) {
      return (accepted: false, waitSeconds: 0);
    }
    final record = jsonDecode(encoded) as Map<String, dynamic>;
    final verifier = base64Decode(record['verifier'] as String);
    final salt = base64Decode(record['salt'] as String);
    final failed = record['failed'] as int;
    final resume = record['resume'] as int;
    if (record['version'] != 1 ||
        salt.length != 16 ||
        verifier.length != 32 ||
        failed < 0 ||
        resume < 0) {
      throw const FormatException('pin_store');
    }
    final left = resume - _now().millisecondsSinceEpoch;
    if (left > 0) return (accepted: false, waitSeconds: (left + 999) ~/ 1000);
    final value = await _derive(input, salt);
    final match = constantTimeBytesEquality.equals(value, verifier);
    final count = match ? 0 : failed + 1;
    final wait = delay(count);
    if (!match || failed != 0) {
      record['failed'] = count;
      record['resume'] = wait == 0
          ? 0
          : _now().millisecondsSinceEpoch + 1000 * wait;
      await _vault.put(_slot, jsonEncode(record));
    }
    return (accepted: match, waitSeconds: wait);
  });
}
