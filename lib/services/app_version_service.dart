import 'package:package_info_plus/package_info_plus.dart';

typedef PackageInfoLoader = Future<PackageInfo> Function();

abstract interface class AppVersionProvider {
  Future<String> getCurrentVersion();
}

class AppVersionService implements AppVersionProvider {
  const AppVersionService({PackageInfoLoader? packageInfoLoader})
    : _packageInfoLoader = packageInfoLoader;

  final PackageInfoLoader? _packageInfoLoader;

  @override
  Future<String> getCurrentVersion() async {
    final info = await (_packageInfoLoader ?? PackageInfo.fromPlatform)();
    final version = info.version.trim();
    final match = RegExp(r'^(\d+\.\d+\.\d+)(?:\+\S+)?$').firstMatch(version);
    if (match == null) {
      throw const AppVersionException('无法读取当前应用版本。');
    }
    return match.group(1)!;
  }
}

class AppVersionException implements Exception {
  const AppVersionException(this.message);

  final String message;

  @override
  String toString() => message;
}
