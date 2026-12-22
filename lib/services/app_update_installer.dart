import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Hands a verified update file to the platform installer.
///
/// Android: opens the system package installer for the APK (the system
/// enforces the same-signature rule for replacement installs; the native
/// side additionally checks the archive’s package name matches this app).
/// Windows: launches the verified setup executable and lets the OS/UAC
/// prompt decide (running the installer does not weaken any Authenticode
/// check the OS performs; unsigned installers show Windows’ unknown
/// publisher warning, which the UI states explicitly).
/// Other platforms (including iOS) have no self-update path.
abstract interface class AppUpdateInstaller {
  Future<void> openInstaller(File file);
}

class AppUpdateException implements Exception {
  const AppUpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}

class MethodChannelAppUpdateInstaller implements AppUpdateInstaller {
  const MethodChannelAppUpdateInstaller({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'dev.codex.cipherbook/app_update',
  );

  final MethodChannel _channel;

  @override
  Future<void> openInstaller(File file) async {
    final method = switch (defaultTargetPlatform) {
      TargetPlatform.android => 'installApk',
      TargetPlatform.windows => 'launchInstaller',
      _ => null,
    };
    if (method == null) {
      throw const AppUpdateException('当前平台不支持应用内更新安装。');
    }
    try {
      await _channel.invokeMethod<void>(method, file.path);
    } on PlatformException catch (error) {
      throw AppUpdateException(switch (error.code) {
        'invalid_package' => '下载的文件不是有效的 Cipherbook 安装包，已拒绝安装。',
        'invalid_file' => '下载的文件无效或已被移除，无法安装。',
        'no_installer' => '系统找不到可用的安装程序。',
        _ => '无法打开系统安装程序，请在 GitHub Release 页面手动更新。',
      });
    } on MissingPluginException {
      throw const AppUpdateException('当前平台不支持应用内更新安装。');
    }
  }
}
