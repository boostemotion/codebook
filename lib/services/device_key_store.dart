import 'package:flutter/services.dart';

abstract class DeviceKeyStore {
  Future<bool> isSupported();

  Future<bool> hasWrappedDekCache();

  Future<void> storeWrappedDek(Uint8List wrappedDekBytes);

  Future<Uint8List?> readWrappedDek();

  Future<void> clear();
}

/// Optional capability for platforms that distinguish strong from weak
/// biometrics (Android). Existing stores that do not implement this keep
/// working: the controller falls back to [DeviceKeyStore.isSupported]
/// and treats the device as strong-only.
abstract interface class WeakBiometricCapableDeviceKeyStore
    implements DeviceKeyStore {
  /// `'strong'`, `'weak'`, `'not_enrolled'` (hardware present, no
  /// biometric enrolled), `'unavailable'` (hardware reported by the
  /// platform but not authenticatable by third-party apps), or `'none'`
  /// per the platform authenticator classification, independent of any
  /// user opt-in.
  Future<String> biometricCapability();

  /// Aligns the native authenticator/key policy with the user opt-in.
  /// Implementations must cleanly replace keys/cache when the policy
  /// changes so no half-configured state remains.
  Future<void> setWeakBiometricAllowed(bool allowed);
}

/// A native quick-unlock failure with a stable machine-readable [code]
/// and a user-facing Chinese [message] (never raw platform internals,
/// credentials, keys, or vault data).
class DeviceKeyStoreException implements Exception {
  const DeviceKeyStoreException({required this.code, required this.message});

  final String code;
  final String message;

  @override
  String toString() => message;
}

String _messageForCode(String code) => switch (code) {
  'weak_not_allowed' => '当前设备仅支持弱级人脸识别，请先开启“允许弱级人脸快速解锁”。',
  'biometric_unavailable' => '当前设备没有可用的生物识别（指纹或面容未录入），无法使用快速解锁。主密码解锁不受影响。',
  'biometric_canceled' => '已取消生物识别验证。',
  'biometric_lockout' => '生物识别尝试次数过多，已被系统暂时锁定，请稍后再试。',
  'invalidated_key' => '本机快速解锁密钥已失效（生物识别录入可能已变更），请重新开启快速解锁。',
  'store_failed' => '保存快速解锁密钥失败，请重试。',
  'read_failed' => '快速解锁读取失败，请使用主密码解锁。',
  _ => '快速解锁操作失败，请使用主密码解锁。',
};

class MethodChannelDeviceKeyStore
    implements WeakBiometricCapableDeviceKeyStore {
  static const MethodChannel _channel = MethodChannel(
    'dev.codex.cipherbook/device_key_store',
  );

  DeviceKeyStoreException _mapError(PlatformException error) {
    return DeviceKeyStoreException(
      code: error.code,
      message: _messageForCode(error.code),
    );
  }

  @override
  Future<void> clear() async {
    try {
      await _channel.invokeMethod<void>('clear');
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      throw _mapError(error);
    }
  }

  @override
  Future<bool> isSupported() async {
    try {
      return (await _channel.invokeMethod<bool>('isSupported')) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      throw _mapError(error);
    }
  }

  @override
  Future<String> biometricCapability() async {
    try {
      final value = await _channel.invokeMethod<String>('biometricCapability');
      return switch (value) {
        'strong' => 'strong',
        'weak' => 'weak',
        'not_enrolled' => 'not_enrolled',
        'unavailable' => 'unavailable',
        _ => 'none',
      };
    } on MissingPluginException {
      // Platforms without a capability channel (iOS/Windows) expose a
      // single biometric class: supported means strong-equivalent.
      return (await isSupported()) ? 'strong' : 'none';
    } on PlatformException catch (error) {
      throw _mapError(error);
    }
  }

  @override
  Future<void> setWeakBiometricAllowed(bool allowed) async {
    try {
      await _channel.invokeMethod<void>('setWeakBiometricAllowed', allowed);
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      throw _mapError(error);
    }
  }

  @override
  Future<bool> hasWrappedDekCache() async {
    try {
      return (await _channel.invokeMethod<bool>('hasWrappedDekCache')) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      throw _mapError(error);
    }
  }

  @override
  Future<Uint8List?> readWrappedDek() async {
    try {
      final bytes = await _channel.invokeMethod<Uint8List>('readWrappedDek');
      return bytes;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      throw _mapError(error);
    }
  }

  @override
  Future<void> storeWrappedDek(Uint8List wrappedDekBytes) async {
    try {
      await _channel.invokeMethod<void>('storeWrappedDek', wrappedDekBytes);
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      throw _mapError(error);
    }
  }
}
