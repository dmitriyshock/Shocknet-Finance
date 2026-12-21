import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:monekin/core/database/services/user-setting/user_setting_service.dart';
import 'package:monekin/core/services/shocknight/pin_lock.dart';
import 'package:monekin/core/utils/logger.dart';
import 'package:rxdart/rxdart.dart';

enum AppLockAuthResult { success, failed, noCredentials }

/// Two independently optional gates. A user who enabled both can open the
/// application with either credential. Local data never stores the PIN itself.
class AppLockService {
  AppLockService._();
  static final AppLockService instance = AppLockService._();

  /// How long the app can stay in background before asking to authenticate again
  static const relockAfter = Duration(seconds: 30);

  final _auth = LocalAuthentication();

  /// Whether the app is currently hidden behind the lock screen
  final ValueNotifier<bool> isLocked = ValueNotifier(false);

  static const _platform = MethodChannel('com.shocknight.finance/security');
  static bool get android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get deviceEnabled => appStateSettings[SettingKey.appLock] == '1';
  bool _pinEnabled = false;
  bool get pinEnabled => _pinEnabled;
  bool get isEnabled => deviceEnabled || pinEnabled;
  final _protection = BehaviorSubject<bool>.seeded(false);
  Stream<bool> get protection => _protection.stream;

  Future<void> prepare() async {
    if (android) {
      try {
        _pinEnabled = await PinLock.device.configured();
      } catch (_) {
        // A temporary Keystore failure must not grant access.
        _pinEnabled = true;
      }
    }
    isLocked.value = isEnabled;
    await _refresh();
  }

  Future<void> _refresh() async {
    _protection.add(isEnabled);
    if (android) {
      await _platform.invokeMethod<void>('secureWindow', isEnabled);
    }
  }

  Future<void> setPin(String? code) async {
    if (!android) throw UnsupportedError('Android');
    if (code == null) {
      await PinLock.device.remove();
    } else {
      await PinLock.device.set(code);
    }
    _pinEnabled = code != null;
    await _refresh();
  }

  Future<bool> eraseLocal() async =>
      android &&
      (await _platform.invokeMethod<bool>('clearLocalData') ?? false);

  /// Whether the device can authenticate the user (it has a biometric, PIN,
  /// pattern or password configured). Always false on unsupported platforms.
  Future<bool> isDeviceSupported() async {
    try {
      return await _auth.isDeviceSupported();
    } catch (e) {
      Logger.printDebug('Device authentication not available: $e');
      return false;
    }
  }

  /// Prompts the device authentication.
  ///
  /// Only [AppLockAuthResult.noCredentials] means the device has no screen lock
  /// configured. Any other problem is a [AppLockAuthResult.failed], so callers
  /// never open the lock because of a transient error.
  Future<AppLockAuthResult> authenticate(String reason) async {
    try {
      final ok = await _auth.authenticate(localizedReason: reason);
      return ok ? AppLockAuthResult.success : AppLockAuthResult.failed;
    } on LocalAuthException catch (e) {
      Logger.printDebug('Authentication failed: ${e.code}');
      // Windows reports an unconfigured Windows Hello as `noBiometricsEnrolled`
      final noCredentials =
          e.code == LocalAuthExceptionCode.noCredentialsSet ||
          e.code == LocalAuthExceptionCode.noBiometricsEnrolled;
      return noCredentials
          ? AppLockAuthResult.noCredentials
          : AppLockAuthResult.failed;
    } catch (e) {
      Logger.printDebug('Authentication failed: $e');
      return AppLockAuthResult.failed;
    }
  }

  Future<bool> setEnabled(bool value) async {
    final changed = await UserSettingService.instance.setItem(
      SettingKey.appLock,
      value ? '1' : '0',
    );
    await _refresh();
    return changed;
  }
}
