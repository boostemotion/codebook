import 'dart:convert';
import 'dart:math';

import 'package:cipherbook/models/vault_models.dart';
import 'package:cipherbook/presentation/app/cipherbook_prism_app.dart';
import 'package:cipherbook/services/clipboard_service.dart';
import 'package:cipherbook/services/crypto_service.dart';
import 'package:cipherbook/services/device_key_store.dart';
import 'package:cipherbook/services/import_export_service.dart';
import 'package:cipherbook/services/password_generator_service.dart';
import 'package:cipherbook/services/quick_unlock_preference_store.dart';
import 'package:cipherbook/services/vault_repository.dart';
import 'package:cipherbook/state/vault_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('controller policy decision', () {
    test('weak capability without opt-in is unsupported', () async {
      final store = _FakeWeakCapableStore(capability: 'weak');
      final controller = _buildController(store: store);
      addTearDown(controller.dispose);
      await controller.bootstrap();

      expect(controller.quickUnlockCapability, 'weak');
      expect(controller.quickUnlockSupported, isFalse);
      expect(controller.weakBiometricQuickUnlockAllowed, isFalse);
      expect(store.setWeakCalls, [false]);

      await controller.createVault('master-pass');
      final enable = await controller.enableQuickUnlock();
      expect(enable.succeeded, isFalse);
      expect(enable.error.toString(), contains('弱级人脸'));
      await controller.lock();
    });

    test(
      'explicit opt-in enables weak flow; opting out resets cleanly',
      () async {
        final store = _FakeWeakCapableStore(capability: 'weak');
        final controller = _buildController(store: store);
        addTearDown(controller.dispose);
        await controller.bootstrap();
        await controller.createVault('master-pass');

        final optIn = await controller.setAllowWeakBiometricQuickUnlock(true);
        expect(optIn.succeeded, isTrue, reason: '${optIn.error}');
        expect(controller.quickUnlockSupported, isTrue);
        expect(controller.weakBiometricQuickUnlockAllowed, isTrue);

        final enable = await controller.enableQuickUnlock();
        expect(enable.succeeded, isTrue, reason: '${enable.error}');
        expect(controller.quickUnlockEnabled, isTrue);
        expect(store.storedBytes, isNotNull);

        final optOut = await controller.setAllowWeakBiometricQuickUnlock(false);
        expect(optOut.succeeded, isTrue);
        expect(controller.quickUnlockSupported, isFalse);
        expect(controller.quickUnlockEnabled, isFalse);
        // Native policy flip replaced the cache: nothing half-configured.
        expect(store.storedBytes, isNull);
        expect(store.setWeakCalls, containsAll(<bool>[true, false]));

        await controller.lock();
      },
    );

    test('not-enrolled hardware is distinct from unsupported', () async {
      final store = _FakeWeakCapableStore(capability: 'not_enrolled');
      final controller = _buildController(store: store);
      addTearDown(controller.dispose);
      await controller.bootstrap();

      expect(controller.quickUnlockCapability, 'not_enrolled');
      expect(controller.quickUnlockSupported, isFalse);
      expect(store.setWeakCalls, isEmpty);
    });

    test('unavailable hardware state is distinct from unsupported', () async {
      final store = _FakeWeakCapableStore(capability: 'unavailable');
      final controller = _buildController(store: store);
      addTearDown(controller.dispose);
      await controller.bootstrap();

      expect(controller.quickUnlockCapability, 'unavailable');
      expect(controller.quickUnlockSupported, isFalse);
      expect(store.setWeakCalls, isEmpty);
    });

    test('strong capability keeps the strong-only default path', () async {
      final store = _FakeWeakCapableStore(capability: 'strong');
      final controller = _buildController(store: store);
      addTearDown(controller.dispose);
      await controller.bootstrap();
      await controller.createVault('master-pass');

      expect(controller.quickUnlockSupported, isTrue);
      // Weak opt-in is never pushed to a strong device.
      expect(store.setWeakCalls, isNot(contains(true)));

      final enable = await controller.enableQuickUnlock();
      expect(enable.succeeded, isTrue, reason: '${enable.error}');
      expect(controller.quickUnlockEnabled, isTrue);

      await controller.lock();
    });

    test('invalidated cache shows not-enabled and can re-enable', () async {
      final repository = _MemoryVaultRepository();
      final store = _FakeWeakCapableStore(capability: 'strong');
      final preferences = MemoryQuickUnlockPreferenceStore();

      final first = _buildController(
        repository: repository,
        store: store,
        preferences: preferences,
      );
      await first.bootstrap();
      await first.createVault('master-pass');
      await first.enableQuickUnlock();
      expect(first.quickUnlockEnabled, isTrue);
      first.dispose();

      // Simulate the native probe finding a permanently invalidated key:
      // cache and keys are gone before the next bootstrap probes them.
      store.invalidateCache();

      final second = _buildController(
        repository: repository,
        store: store,
        preferences: preferences,
      );
      addTearDown(second.dispose);
      await second.bootstrap();
      expect(second.quickUnlockSupported, isTrue);
      expect(second.quickUnlockEnabled, isFalse);

      await second.unlock('master-pass');
      final reenable = await second.enableQuickUnlock();
      expect(reenable.succeeded, isTrue, reason: '${reenable.error}');
      expect(second.quickUnlockEnabled, isTrue);

      await second.lock();
    });
  });

  group('native error mapping', () {
    const channel = MethodChannel('dev.codex.cipherbook/device_key_store');
    final store = MethodChannelDeviceKeyStore();

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('weak_not_allowed maps to a weak-face guidance message', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'weak_not_allowed');
          });

      await expectLater(
        store.storeWrappedDek(Uint8List.fromList([1])),
        throwsA(
          isA<DeviceKeyStoreException>()
              .having((e) => e.code, 'code', 'weak_not_allowed')
              .having((e) => e.message, 'message', contains('弱级人脸')),
        ),
      );
    });

    test('lockout on read maps to a lockout message', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'biometric_lockout');
          });

      await expectLater(
        store.readWrappedDek(),
        throwsA(
          isA<DeviceKeyStoreException>().having(
            (e) => e.message,
            'message',
            contains('暂时锁定'),
          ),
        ),
      );
    });

    test('capability passes through not_enrolled', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            return 'not_enrolled';
          });

      expect(await store.biometricCapability(), 'not_enrolled');
    });

    test('capability passes through unavailable', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            return 'unavailable';
          });

      expect(await store.biometricCapability(), 'unavailable');
    });

    test(
      'capability falls back to isSupported without a native channel',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'isSupported') {
                return true;
              }
              throw MissingPluginException();
            });

        expect(await store.biometricCapability(), 'strong');
      },
    );
  });

  testWidgets('Android dialog: weak switch gates the enable action', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);

    final store = _FakeWeakCapableStore(capability: 'weak');
    final controller = _buildController(store: store);
    addTearDown(controller.dispose);
    await controller.bootstrap();
    await controller.createVault('master-pass');

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工具').last);
    await tester.pumpAndSettle();

    expect(find.text('仅支持弱级人脸，尚未开启'), findsOneWidget);
    expect(find.textContaining('面容识别'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('prism-tools-quick-unlock')));
    await tester.pumpAndSettle();

    // Warning + opt-in switch; enable stays hidden until the user opts in.
    expect(find.textContaining('更容易被照片或视频欺骗'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('prism-quick-unlock-allow-weak')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('prism-quick-unlock-enable')),
      findsNothing,
    );

    await tester.tap(
      find.byKey(const ValueKey('prism-quick-unlock-allow-weak')),
    );
    await tester.pumpAndSettle();
    expect(controller.weakBiometricQuickUnlockAllowed, isTrue);
    expect(
      find.byKey(const ValueKey('prism-quick-unlock-enable')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('prism-quick-unlock-enable')));
    await tester.pumpAndSettle();
    expect(controller.quickUnlockEnabled, isTrue);

    await controller.lock();
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpAndSettle();
  });

  testWidgets('Android not-enrolled state is labeled truthfully', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);

    final store = _FakeWeakCapableStore(capability: 'not_enrolled');
    final controller = _buildController(store: store);
    addTearDown(controller.dispose);
    await controller.bootstrap();
    await controller.createVault('master-pass');

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工具').last);
    await tester.pumpAndSettle();

    expect(find.text('尚未录入指纹或面容'), findsOneWidget);
    expect(find.text('当前设备不支持'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('prism-tools-quick-unlock')));
    await tester.pumpAndSettle();
    expect(find.textContaining('尚未录入指纹或面容'), findsWidgets);
    expect(find.textContaining('设备支持生物识别'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('prism-quick-unlock-enable')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('prism-quick-unlock-allow-weak')),
      findsNothing,
    );

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    await controller.lock();
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpAndSettle();
  });

  testWidgets('Android unavailable state explains the platform boundary', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);

    final store = _FakeWeakCapableStore(capability: 'unavailable');
    final controller = _buildController(store: store);
    addTearDown(controller.dispose);
    await controller.bootstrap();
    await controller.createVault('master-pass');

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工具').last);
    await tester.pumpAndSettle();

    expect(find.text('系统生物识别不可用'), findsOneWidget);
    expect(find.text('当前设备不支持'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('prism-tools-quick-unlock')));
    await tester.pumpAndSettle();
    expect(find.textContaining('系统生物识别当前不可用'), findsOneWidget);
    expect(find.textContaining('未把生物识别接口开放给第三方应用'), findsOneWidget);
    expect(find.textContaining('不需要反复重试'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('prism-quick-unlock-enable')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('prism-quick-unlock-allow-weak')),
      findsNothing,
    );

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    await controller.lock();
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpAndSettle();
  });
}

VaultController _buildController({
  _MemoryVaultRepository? repository,
  required _FakeWeakCapableStore store,
  MemoryQuickUnlockPreferenceStore? preferences,
}) {
  return VaultController(
    repository: repository ?? _MemoryVaultRepository(),
    cryptoService: _FastCryptoService(),
    importExportService: _NoopImportExportService(),
    deviceKeyStore: store,
    passwordGeneratorService: PasswordGeneratorService(random: Random(1)),
    clipboardService: _MemoryClipboardService(),
    quickUnlockPreferenceStore:
        preferences ?? MemoryQuickUnlockPreferenceStore(),
  );
}

/// Simulates the Android native store, including its policy-flip cleanup:
/// changing the weak policy discards keys/cache, and an invalidated key
/// disappears from the cache probe.
class _FakeWeakCapableStore implements WeakBiometricCapableDeviceKeyStore {
  _FakeWeakCapableStore({required this.capability});

  final String capability;
  final List<bool> setWeakCalls = [];
  bool _nativeWeakAllowed = false;
  Uint8List? storedBytes;

  void invalidateCache() {
    storedBytes = null;
  }

  @override
  Future<String> biometricCapability() async => capability;

  @override
  Future<void> setWeakBiometricAllowed(bool allowed) async {
    setWeakCalls.add(allowed);
    if (allowed != _nativeWeakAllowed) {
      _nativeWeakAllowed = allowed;
      storedBytes = null;
    }
  }

  @override
  Future<bool> isSupported() async =>
      capability == 'strong' || (capability == 'weak' && _nativeWeakAllowed);

  @override
  Future<bool> hasWrappedDekCache() async => storedBytes != null;

  @override
  Future<void> storeWrappedDek(Uint8List wrappedDekBytes) async {
    storedBytes = Uint8List.fromList(wrappedDekBytes);
  }

  @override
  Future<Uint8List?> readWrappedDek() async => storedBytes;

  @override
  Future<void> clear() async {
    storedBytes = null;
  }
}

class _FastCryptoService extends CryptoService {
  @override
  Future<Uint8List> deriveKekBytes(String password, KdfConfig kdf) async {
    final source = utf8.encode(password);
    final result = Uint8List(32);
    for (var index = 0; index < result.length; index++) {
      result[index] = source[index % source.length];
    }
    return result;
  }
}

class _MemoryVaultRepository extends VaultRepository {
  EncryptedVaultDocument? document;

  @override
  Future<bool> exists() async => document != null;

  @override
  Future<VaultLoadResult> inspect() async => document == null
      ? const VaultLoadResult(state: VaultStorageState.absent)
      : VaultLoadResult(
          state: VaultStorageState.available,
          document: document,
          rawBytes: document!.encode(),
        );

  @override
  Future<EncryptedVaultDocument?> load() async => document;

  @override
  Future<Uint8List?> loadRaw() async => document?.encode();

  @override
  Future<void> save(EncryptedVaultDocument next) async {
    document = next;
  }

  @override
  Future<void> importRaw(Uint8List bytes) async {
    document = EncryptedVaultDocument.decode(bytes);
  }
}

class _NoopImportExportService extends ImportExportService {
  @override
  Future<String?> pickImportPath() async => null;

  @override
  Future<Uint8List> readFile(String path) async => Uint8List(0);

  @override
  Future<void> writeFile(String path, Uint8List bytes) async {}
}

class _MemoryClipboardService extends ClipboardService {
  @override
  Future<void> copyText(
    String text, {
    Duration clearAfter = const Duration(seconds: 30),
  }) async {}
}
