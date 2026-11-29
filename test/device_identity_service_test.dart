import 'package:cipherbook/services/device_identity_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('normalizes platform device names for display and storage', () {
    expect(normalizeDeviceName('  Office \n  PC  '), 'Office PC');
    expect(normalizeDeviceName('\u0000\u0001  '), isNull);
    expect(normalizeDeviceName(null), isNull);
    expect(normalizeDeviceName('名' * 140)!.runes.length, 128);
  });

  test('reads the native device name through the method channel', () async {
    const channel = MethodChannel(
      MethodChannelDeviceIdentityService.channelName,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'getName');
          return '  Studio    Workstation ';
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final service = MethodChannelDeviceIdentityService(channel: channel);

    expect(await service.getDeviceName(), 'Studio Workstation');
  });

  test(
    'falls back to a platform name when the native API is unavailable',
    () async {
      const channel = MethodChannel(
        MethodChannelDeviceIdentityService.channelName,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'unavailable');
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final service = MethodChannelDeviceIdentityService(channel: channel);

      expect(await service.getDeviceName(), fallbackDeviceName());
    },
  );
}
