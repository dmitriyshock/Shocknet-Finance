import 'package:monekin/core/services/shocknight/secret_vault.dart';

class MemoryVault implements SecretVault {
  final values = <String, String>{};
  @override
  Future<void> erase() async => values.clear();
  @override
  Future<String?> read(String name) async => values[name];
  @override
  Future<void> put(String name, String? value) async {
    if (value == null) {
      values.remove(name);
    } else {
      values[name] = value;
    }
  }
}
