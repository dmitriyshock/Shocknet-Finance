import 'package:monekin/core/services/shocknight/google_access.dart';
import 'package:monekin/core/services/shocknight/network.dart';

class FakeGoogle implements GoogleAccess {
  String account = 'first@example.test';
  bool authorized = true;
  final grants = <GoogleService>[];
  final revokeCalls = <String>[];
  final cleared = <String>[];
  @override
  Future<GoogleGrant> grant(
    GoogleService service, {
    String? email,
    bool interactive = false,
  }) async {
    if (!authorized) throw const ServiceFailure('reauthorize');
    grants.add(service);
    return (email: email ?? account, token: 'test-${grants.length}');
  }

  @override
  Future<void> revoke(GoogleService service, String email) async =>
      revokeCalls.add(email);
  @override
  Future<void> clear(GoogleService service, String token) async =>
      cleared.add(token);
}

class MemoryJobs implements FinanceJobs {
  final scheduled = <String, int>{};
  @override
  Future<void> schedule(String key, int minutes) async =>
      scheduled[key] = minutes;
  @override
  Future<void> cancel(String key) async {
    scheduled.remove(key);
  }

  @override
  Future<void> cancelAll() async => scheduled.clear();
}
