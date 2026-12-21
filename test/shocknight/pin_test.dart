import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/core/services/shocknight/pin_lock.dart';

import 'memory_vault.dart';

void main() {
  test('only exactly six decimal digits can become an app PIN', () async {
    final lock = PinLock(MemoryVault());
    for (final rejected in [
      '',
      '01234',
      '1234567',
      '12a456',
      '１２３４５６',
      ' 123456',
      '123456\n',
    ]) {
      expect(PinLock.valid(rejected), isFalse);
      await expectLater(lock.set(rejected), throwsFormatException);
    }
    expect(PinLock.valid('000789'), isTrue);
    expect(await lock.configured(), isFalse);
    expect((await lock.verify('000789')).accepted, isFalse);
  });

  test(
    'bounded backoff survives relaunch and successful verification resets it',
    () async {
      var time = DateTime.utc(2026, 1, 1);
      final vault = MemoryVault();
      PinLock restart() => PinLock(vault, clock: () => time);
      final lock = restart();
      const correct = '034596';
      final task = lock.set(correct);
      await expectLater(lock.verify(correct), throwsStateError);
      await task;
      expect(await restart().configured(), isTrue);
      final slot = vault.values.keys.single;
      final record = jsonDecode(vault.values[slot]!) as Map<String, dynamic>;
      expect(
        record.keys,
        unorderedEquals(['version', 'failed', 'resume', 'salt', 'verifier']),
      );
      expect(record['verifier'], isNot(equals(correct)));
      expect(base64Decode(record['verifier'] as String), hasLength(32));
      expect((await lock.verify(correct)).accepted, isTrue);
      record['failed'] = 4;
      vault.values[slot] = jsonEncode(record);
      expect(await lock.verify('034597'), (accepted: false, waitSeconds: 30));
      time = time.add(const Duration(seconds: 29, milliseconds: 950));
      expect(await restart().verify(correct), (
        accepted: false,
        waitSeconds: 1,
      ));
      time = time.add(const Duration(milliseconds: 50));
      expect(await restart().verify(correct), (accepted: true, waitSeconds: 0));
      expect(jsonDecode(vault.values[slot]!)['failed'], 0);
      expect(jsonDecode(vault.values[slot]!)['resume'], 0);
      expect(
        [
          for (final n in [1, 4, 5, 6, 9, 10, 11, 45]) PinLock.delay(n),
        ],
        [0, 0, 30, 60, 480, 960, 1800, 1800],
      );
      await lock.remove();
      expect(vault.values, isEmpty);
      expect((await lock.verify(correct)).accepted, isFalse);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('invalid verifier does not open or reset the lock', () async {
    final vault = MemoryVault();
    vault.values['security.pin.v1'] = jsonEncode({
      'version': 1,
      'failed': 0,
      'resume': 0,
      'salt': '',
      'verifier': '',
    });
    final pin = PinLock(vault);
    expect(await pin.configured(), isTrue);
    await expectLater(pin.verify('000000'), throwsFormatException);
    expect(await pin.configured(), isTrue);
  });
}
