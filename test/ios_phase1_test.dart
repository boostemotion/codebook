import 'dart:convert';
import 'dart:math';

import 'package:cipherbook/models/vault_models.dart';
import 'package:cipherbook/presentation/app/cipherbook_prism_app.dart';
import 'package:cipherbook/services/clipboard_service.dart';
import 'package:cipherbook/services/crypto_service.dart';
import 'package:cipherbook/services/device_identity_service.dart';
import 'package:cipherbook/services/device_key_store.dart';
import 'package:cipherbook/services/import_export_service.dart';
import 'package:cipherbook/services/lan_network_service.dart';
import 'package:cipherbook/services/password_generator_service.dart';
import 'package:cipherbook/services/vault_repository.dart';
import 'package:cipherbook/state/vault_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_shell/prism_shell.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  group('iOS platform-channel fallbacks (no native handler)', () {
    test('device identity falls back to iPhone on iOS', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      const service = MethodChannelDeviceIdentityService();
      expect(await service.getDeviceName(), 'iPhone');
      expect(fallbackDeviceName(TargetPlatform.iOS), 'iPhone');
    });

    test('device key store reports unsupported when unavailable', () async {
      final store = MethodChannelDeviceKeyStore();
      expect(await store.isSupported(), isFalse);
      expect(await store.hasWrappedDekCache(), isFalse);
      expect(await store.readWrappedDek(), isNull);
      // store/clear must stay silent no-ops without a native handler.
      await store.storeWrappedDek(Uint8List.fromList([1, 2, 3]));
      await store.clear();
    });

    test('LAN network service never calls the channel off Android', () async {
      final calls = <String>[];
      const channel = MethodChannel('dev.codex.cipherbook/lan_network');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final service = LanNetworkService(channel: channel);
      await service.acquireMulticastLock();
      await service.releaseMulticastLock();
      expect(calls, isEmpty);
    });
  });

  group('Liquid Glass platform scoping', () {
    Future<bool> pumpAppAndReadLiquidGlass(
      WidgetTester tester,
      TargetPlatform platform,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.reset);

      final controller = _buildController();
      addTearDown(controller.dispose);
      await controller.bootstrap();
      await tester.pumpWidget(CipherbookPrismApp(controller: controller));
      await tester.pump();

      final element = tester.element(find.byType(FrontendShellApp));
      final liquidGlass = ProviderScope.containerOf(
        element,
      ).read(shellSettingsProvider).liquidGlass;
      debugDefaultTargetPlatformOverride = null;
      return liquidGlass;
    }

    testWidgets('enabled on iOS', (tester) async {
      expect(
        await pumpAppAndReadLiquidGlass(tester, TargetPlatform.iOS),
        isTrue,
      );
    });

    testWidgets('disabled on Android and Windows', (tester) async {
      expect(
        await pumpAppAndReadLiquidGlass(tester, TargetPlatform.android),
        isFalse,
      );
      expect(
        await pumpAppAndReadLiquidGlass(tester, TargetPlatform.windows),
        isFalse,
      );
    });

    testWidgets('reduce motion turns glass off in the shell', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 600);
      addTearDown(tester.view.reset);

      Future<bool> glassEnabled({required bool disableAnimations}) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              initialShellSettingsProvider.overrideWithValue(
                const ShellSettings(liquidGlass: true),
              ),
            ],
            child: MediaQuery(
              data: MediaQueryData(
                size: const Size(800, 600),
                disableAnimations: disableAnimations,
              ),
              child: const FrontendShellApp(
                title: 'Cipherbook',
                supportedLocales: [Locale('zh', 'CN')],
                localizationsDelegates: [],
                home: SizedBox.shrink(),
              ),
            ),
          ),
        );
        await tester.pump();
        final scope = tester.widget<LiquidGlassScope>(
          find.byType(LiquidGlassScope),
        );
        return scope.enabled;
      }

      expect(await glassEnabled(disableAnimations: false), isTrue);
      expect(await glassEnabled(disableAnimations: true), isFalse);
    });
  });
}

VaultController _buildController() {
  return VaultController(
    repository: _MemoryVaultRepository(),
    cryptoService: _FastCryptoService(),
    importExportService: _NoopImportExportService(),
    deviceKeyStore: _MemoryDeviceKeyStore(),
    passwordGeneratorService: PasswordGeneratorService(random: Random(1)),
    clipboardService: _MemoryClipboardService(),
  );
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

class _MemoryDeviceKeyStore implements DeviceKeyStore {
  Uint8List? storedBytes;

  @override
  Future<void> clear() async {
    storedBytes = null;
  }

  @override
  Future<bool> isSupported() async => false;

  @override
  Future<bool> hasWrappedDekCache() async => storedBytes != null;

  @override
  Future<Uint8List?> readWrappedDek() async => storedBytes;

  @override
  Future<void> storeWrappedDek(Uint8List wrappedDekBytes) async {
    storedBytes = Uint8List.fromList(wrappedDekBytes);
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
