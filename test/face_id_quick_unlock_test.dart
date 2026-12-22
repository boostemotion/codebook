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

const _passwordKey = ValueKey('prism-master-password');
const _submitKey = ValueKey('prism-unlock-submit');
const _quickCardKey = ValueKey('prism-unlock-quick');
const _faceIdCardText = '使用面容识别快速解锁';
const _dialogKey = ValueKey('prism-quick-unlock-dialog');
const _enableKey = ValueKey('prism-quick-unlock-enable');
const _disableKey = ValueKey('prism-quick-unlock-disable');
const _coldStartKey = ValueKey('prism-quick-unlock-cold-start');
const _toolsQuickUnlockKey = ValueKey('prism-tools-quick-unlock');

void main() {
  testWidgets(
    'iOS: no Face ID action before a vault; prompt after first create '
    'enables it and the unlock card then works',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.reset);

      final store = _FakeDeviceKeyStore(supported: true);
      final controller = _buildController(deviceKeyStore: store);
      addTearDown(controller.dispose);
      await controller.bootstrap();

      await tester.pumpWidget(CipherbookPrismApp(controller: controller));
      await tester.pumpAndSettle();

      // No local vault yet: no Face ID action anywhere.
      expect(controller.canCreateVault, isTrue);
      expect(find.text(_faceIdCardText), findsNothing);
      expect(find.byKey(_dialogKey), findsNothing);

      await _enterPasswordAndSubmit(tester);

      // First successful unlock/create offers Face ID enable (non-blocking:
      // the vault is already unlocked behind the dialog).
      expect(controller.isUnlocked, isTrue);
      expect(find.byKey(_dialogKey), findsOneWidget);
      expect(find.text('面容识别快速解锁'), findsWidgets);

      await tester.tap(find.byKey(_enableKey));
      await tester.pumpAndSettle();
      expect(controller.quickUnlockEnabled, isTrue);
      expect(find.byKey(_dialogKey), findsNothing);

      await controller.lock();
      await tester.pumpAndSettle();
      expect(find.byKey(_quickCardKey), findsOneWidget);
      expect(find.text(_faceIdCardText), findsOneWidget);

      await tester.tap(find.byKey(_quickCardKey));
      await tester.pumpAndSettle();
      expect(controller.isUnlocked, isTrue);

      await controller.lock();
      debugDefaultTargetPlatformOverride = null;
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'iOS: tools dialog enables, allows cold start, disables; password '
    'unlock still works after disabling',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.reset);

      final store = _FakeDeviceKeyStore(supported: true);
      final controller = _buildController(deviceKeyStore: store);
      addTearDown(controller.dispose);
      await controller.bootstrap();
      await controller.createVault('master-pass');

      await tester.pumpWidget(CipherbookPrismApp(controller: controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('工具').last);
      await tester.pumpAndSettle();

      expect(find.text('面容识别快速解锁'), findsOneWidget);
      expect(find.text('设备支持，尚未开启'), findsOneWidget);

      await tester.tap(find.byKey(_toolsQuickUnlockKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_enableKey));
      await tester.pumpAndSettle();
      expect(controller.quickUnlockEnabled, isTrue);

      await tester.tap(find.byKey(_coldStartKey));
      await tester.pumpAndSettle();
      expect(controller.allowQuickUnlockOnFirstLaunch, isTrue);

      await tester.tap(find.byKey(_disableKey));
      await tester.pumpAndSettle();
      expect(controller.quickUnlockEnabled, isFalse);
      expect(controller.allowQuickUnlockOnFirstLaunch, isFalse);

      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();

      await controller.lock();
      await tester.pumpAndSettle();
      expect(find.text(_faceIdCardText), findsNothing);

      await _enterPasswordAndSubmit(tester);
      expect(controller.isUnlocked, isTrue);
      expect(find.byKey(_dialogKey), findsNothing);

      await controller.lock();
      debugDefaultTargetPlatformOverride = null;
      await tester.pumpAndSettle();
    },
  );

  testWidgets('iOS unsupported: actionable message, no enable action, password '
      'unlock unaffected and no prompt', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);

    final store = _FakeDeviceKeyStore(supported: false);
    final controller = _buildController(deviceKeyStore: store);
    addTearDown(controller.dispose);
    await controller.bootstrap();
    await controller.createVault('master-pass');

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工具').last);
    await tester.pumpAndSettle();
    expect(find.text('当前设备不支持'), findsOneWidget);

    await tester.tap(find.byKey(_toolsQuickUnlockKey));
    await tester.pumpAndSettle();
    final unsupported = tester
        .widget<Text>(
          find.byKey(const ValueKey('prism-quick-unlock-unsupported')),
        )
        .data!;
    expect(unsupported, contains('录入面容'));
    expect(unsupported, contains('主密码解锁不受影响'));
    expect(find.byKey(_enableKey), findsNothing);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    await controller.lock();
    await tester.pumpAndSettle();
    await _enterPasswordAndSubmit(tester);
    expect(controller.isUnlocked, isTrue);
    expect(find.byKey(_dialogKey), findsNothing);

    await controller.lock();
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpAndSettle();
  });

  testWidgets('Android: quick-unlock settings reachable, no Face ID labels', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);

    final store = _FakeDeviceKeyStore(supported: true);
    final controller = _buildController(deviceKeyStore: store);
    addTearDown(controller.dispose);
    await controller.bootstrap();

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();
    await _enterPasswordAndSubmit(tester);
    expect(controller.isUnlocked, isTrue);
    expect(find.byKey(_dialogKey), findsNothing);

    await tester.tap(find.text('工具').last);
    await tester.pumpAndSettle();
    expect(find.text('快速解锁'), findsOneWidget);
    expect(find.text('面容识别快速解锁'), findsNothing);

    // The card must be tappable even though quick unlock is not enabled
    // yet; the dialog uses generic system-auth labels on Android.
    await tester.tap(find.byKey(_toolsQuickUnlockKey));
    await tester.pumpAndSettle();
    expect(find.byKey(_dialogKey), findsOneWidget);
    expect(find.textContaining('面容识别'), findsNothing);

    await tester.tap(find.byKey(_enableKey));
    await tester.pumpAndSettle();
    expect(controller.quickUnlockEnabled, isTrue);
    expect(find.byKey(_coldStartKey), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byKey(_dialogKey), findsNothing);

    await controller.lock();
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpAndSettle();
  });

  testWidgets('Android unsupported shows the concrete biometric reason', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);

    final store = _FakeDeviceKeyStore(supported: false);
    final controller = _buildController(deviceKeyStore: store);
    addTearDown(controller.dispose);
    await controller.bootstrap();
    await controller.createVault('master-pass');

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工具').last);
    await tester.pumpAndSettle();
    expect(find.text('当前设备不支持'), findsOneWidget);

    await tester.tap(find.byKey(_toolsQuickUnlockKey));
    await tester.pumpAndSettle();
    expect(find.textContaining('没有可用的生物识别'), findsWidgets);
    expect(find.byKey(_enableKey), findsNothing);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    await controller.lock();
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpAndSettle();
  });

  testWidgets('iOS cold start: new session with cold-start enabled shows '
      'the Face ID card before any password entry', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);

    final repository = _MemoryVaultRepository();
    final store = _FakeDeviceKeyStore(supported: true);
    final preferences = MemoryQuickUnlockPreferenceStore();

    final first = _buildController(
      repository: repository,
      deviceKeyStore: store,
      quickUnlockPreferenceStore: preferences,
    );
    await first.bootstrap();
    await first.createVault('master-pass');
    expect(await first.enableQuickUnlock(), isA<VaultOperationResult>());
    expect(first.quickUnlockEnabled, isTrue);
    await first.setAllowQuickUnlockOnFirstLaunch(true);
    first.dispose();

    final cold = _buildController(
      repository: repository,
      deviceKeyStore: store,
      quickUnlockPreferenceStore: preferences,
    );
    addTearDown(cold.dispose);
    await cold.bootstrap();
    expect(cold.masterPasswordVerifiedThisLaunch, isFalse);
    expect(cold.canUseQuickUnlockNow, isTrue);

    await tester.pumpWidget(CipherbookPrismApp(controller: cold));
    await tester.pumpAndSettle();
    expect(find.text(_faceIdCardText), findsOneWidget);

    await tester.tap(find.byKey(_quickCardKey));
    await tester.pumpAndSettle();
    expect(cold.isUnlocked, isTrue);
    // Face ID unlock itself does not count as password verification.
    expect(cold.masterPasswordVerifiedThisLaunch, isFalse);

    await cold.lock();
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpAndSettle();
  });

  test('iOS unsupported enable error names Face ID actionably', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final controller = _buildController(
      deviceKeyStore: _FakeDeviceKeyStore(supported: false),
    );
    addTearDown(controller.dispose);
    await controller.bootstrap();
    await controller.createVault('master-pass');

    final result = await controller.enableQuickUnlock();
    expect(result.succeeded, isFalse);
    expect(result.error.toString(), contains('面容识别'));
    expect(result.error.toString(), contains('主密码解锁不受影响'));
    await controller.lock();
  });
}

/// The submit button enables from the password field's `onChanged`, so a
/// pump is needed between entering text and tapping it.
Future<void> _enterPasswordAndSubmit(WidgetTester tester) async {
  await tester.enterText(find.byKey(_passwordKey), 'master-pass');
  await tester.pump();
  await tester.ensureVisible(find.byKey(_submitKey));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(_submitKey));
  await tester.pumpAndSettle();
}

VaultController _buildController({
  _MemoryVaultRepository? repository,
  required _FakeDeviceKeyStore deviceKeyStore,
  QuickUnlockPreferenceStore? quickUnlockPreferenceStore,
}) {
  return VaultController(
    repository: repository ?? _MemoryVaultRepository(),
    cryptoService: _FastCryptoService(),
    importExportService: _NoopImportExportService(),
    deviceKeyStore: deviceKeyStore,
    passwordGeneratorService: PasswordGeneratorService(random: Random(1)),
    clipboardService: _MemoryClipboardService(),
    quickUnlockPreferenceStore: quickUnlockPreferenceStore,
  );
}

class _FakeDeviceKeyStore implements DeviceKeyStore {
  _FakeDeviceKeyStore({required this.supported});

  final bool supported;
  Uint8List? storedBytes;

  @override
  Future<void> clear() async {
    storedBytes = null;
  }

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> hasWrappedDekCache() async => storedBytes != null;

  @override
  Future<Uint8List?> readWrappedDek() async => storedBytes;

  @override
  Future<void> storeWrappedDek(Uint8List wrappedDekBytes) async {
    storedBytes = Uint8List.fromList(wrappedDekBytes);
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
