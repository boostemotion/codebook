import 'package:cipherbook/services/app_version_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  test('reads and normalizes the semantic application version', () async {
    final service = AppVersionService(
      packageInfoLoader: () async => PackageInfo(
        appName: 'Cipherbook',
        packageName: 'com.example.cipherbook',
        version: '1.6.12+42',
        buildNumber: '42',
        buildSignature: '',
      ),
    );

    expect(await service.getCurrentVersion(), '1.6.12');
  });

  test('rejects a missing semantic version', () async {
    final service = AppVersionService(
      packageInfoLoader: () async => PackageInfo(
        appName: 'Cipherbook',
        packageName: 'com.example.cipherbook',
        version: 'unknown',
        buildNumber: '',
        buildSignature: '',
      ),
    );

    expect(service.getCurrentVersion(), throwsA(isA<AppVersionException>()));
  });
}
