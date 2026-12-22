import 'dart:io';

import 'package:cipherbook/services/app_update_installer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.codex.cipherbook/app_update');
  final calls = <({String method, Object? args})>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add((method: call.method, args: call.arguments));
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  const installer = MethodChannelAppUpdateInstaller(channel: channel);
  final file = File('/data/user/0/example/files/updates/app.apk');

  test('Android hands the APK path to installApk', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await installer.openInstaller(file);
    expect(calls, [(method: 'installApk', args: file.path)]);
  });

  test('Windows hands the EXE path to launchInstaller', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await installer.openInstaller(file);
    expect(calls, [(method: 'launchInstaller', args: file.path)]);
  });

  test('iOS has no in-app installer', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await expectLater(
      installer.openInstaller(file),
      throwsA(isA<AppUpdateException>()),
    );
    expect(calls, isEmpty);
  });

  test('invalid package errors map to an actionable message', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'invalid_package');
        });

    await expectLater(
      installer.openInstaller(file),
      throwsA(
        isA<AppUpdateException>().having(
          (e) => e.message,
          'message',
          contains('不是有效的'),
        ),
      ),
    );
  });
}
