import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

abstract interface class DeviceIdentityService {
  Future<String> getDeviceName();
}

class MethodChannelDeviceIdentityService implements DeviceIdentityService {
  const MethodChannelDeviceIdentityService({
    MethodChannel? channel,
    this.timeout = const Duration(seconds: 2),
  }) : _channel = channel;

  static const String channelName = 'dev.codex.cipherbook/device_identity';
  static const MethodChannel _defaultChannel = MethodChannel(channelName);

  final MethodChannel? _channel;
  final Duration timeout;

  @override
  Future<String> getDeviceName() async {
    try {
      final value = await (_channel ?? _defaultChannel)
          .invokeMethod<String>('getName')
          .timeout(timeout);
      final normalized = normalizeDeviceName(value);
      if (normalized != null) {
        return normalized;
      }
    } catch (_) {
      // Device naming must never block pairing on an optional platform API.
    }
    return fallbackDeviceName();
  }
}

String? normalizeDeviceName(String? value) {
  if (value == null) {
    return null;
  }
  final withoutControls = value.replaceAll(
    RegExp(r'[\u0000-\u001f\u007f]+'),
    ' ',
  );
  final normalized = withoutControls.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.isEmpty) {
    return null;
  }
  return String.fromCharCodes(normalized.runes.take(128));
}

String fallbackDeviceName([TargetPlatform? platform]) {
  switch (platform ?? defaultTargetPlatform) {
    case TargetPlatform.android:
      return 'Android';
    case TargetPlatform.windows:
      return 'Windows';
    case TargetPlatform.iOS:
      return 'iPhone';
    case TargetPlatform.macOS:
      return 'Mac';
    case TargetPlatform.linux:
      return 'Linux';
    case TargetPlatform.fuchsia:
      return 'Cipherbook';
  }
}
