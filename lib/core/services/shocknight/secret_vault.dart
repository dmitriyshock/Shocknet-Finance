import 'package:flutter/services.dart';

/// Implemented by Android Keystore. It is intentionally not backed by SQLite.
abstract interface class SecretVault {
  Future<String?> read(String name);
  Future<void> put(String name, String? value);
  Future<void> erase();
}

class DeviceVault implements SecretVault {
  const DeviceVault();
  static const channel = MethodChannel('com.shocknight.finance/private');

  @override
  Future<String?> read(String name) => channel.invokeMethod('read', name);

  @override
  Future<void> put(String name, String? value) =>
      channel.invokeMethod<void>('write', {'name': name, 'value': value});

  @override
  Future<void> erase() => channel.invokeMethod<void>('erase');
}
