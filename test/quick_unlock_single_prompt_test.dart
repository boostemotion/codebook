import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cipherbook/models/vault_models.dart';
import 'package:cipherbook/presentation/app/cipherbook_prism_app.dart';
import 'package:cipherbook/services/clipboard_service.dart';
import 'package:cipherbook/services/crypto_service.dart';
import 'package:cipherbook/services/device_key_store.dart';
import 'package:cipherbook/services/import_export_service.dart';
import 'package:cipherbook/services/password_generator_service.dart';
import 'package:cipherbook/services/vault_repository.dart';
import 'package:cipherbook/state/vault_controller.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/widgets.dart' show AppLifecycleState, Size, ValueKey;
import 'package:flutter/services.dart' show Uint8List;
import 'package:flutter_test/flutter_test.dart';

const _passwordKey = ValueKey('prism-master-password');
const _submitKey = ValueKey('prism-unlock-submit');
const _quickCardKey = ValueKey('prism-unlock-quick');

void main() {
  testWidgets(
    'opening the app and resuming never prompt; one tap prompts once',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.reset);

      final store = _CountingDeviceKeyStore(supported: true);
      final controller = _buildController(store);
      addTearDown(controller.dispose);
      await controller.bootstrap();
      await controller.createVault('master-pass');
      await controller.enableQuickUnlock();
      await controller.lock();

      await tester.pumpWidget(CipherbookPrismApp(controller: controller));
      await tester.pumpAndSettle();

      // Merely opening the app (locked unlock page) must not read the
      // biometric-gated cache: no prompt before an explicit tap.
      expect(store.readCount, 0);
      expect(find.byKey(_quickCardKey), findsOneWidget);

      await tester.tap(find.byKey(_quickCardKey));
      await tester.pumpAndSettle();
      expect(controller.isUnlocked, isTrue);
      // Exactly one biometric-gated read for the one unlock action.
      expect(store.readCount, 1);

      // Resuming/foregrounding must not prompt again after an in-app unlock.
      await controller.handleAppLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(store.readCount, 1);
      expect(controller.isUnlocked, isTrue);

      // Backgrounding locks (auto-lock policy preserved); reopening shows
      // the unlock page without prompting until the user taps again.
      await controller.handleAppLifecycle(AppLifecycleState.paused);
      await tester.pumpAndSettle();
      expect(controller.isUnlocked, isFalse);
      expect(store.readCount, 1);

      await tester.tap(find.byKey(_quickCardKey));
      await tester.pumpAndSettle();
      expect(controller.isUnlocked, isTrue);
      expect(store.readCount, 2);

      await controller.lock();
      debugDefaultTargetPlatformOverride = null;
      await tester.pumpAndSettle();
    },
  );

  testWidgets('cancelled Face ID keeps password unlock usable', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);

    final store = _CountingDeviceKeyStore(supported: true);
    final controller = _buildController(store);
    addTearDown(controller.dispose);
    await controller.bootstrap();
    await controller.createVault('master-pass');
    await controller.enableQuickUnlock();
    // Simulate the user cancelling the system prompt (native returns nil).
    store.returnNullOnRead = true;
    await controller.lock();

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(_quickCardKey));
    await tester.pumpAndSettle();
    expect(store.readCount, 1);
    expect(controller.isUnlocked, isFalse);
    expect(find.textContaining('请使用主密码解锁'), findsOneWidget);

    // Password fallback still works and does not touch the biometric store.
    await tester.enterText(find.byKey(_passwordKey), 'master-pass');
    await tester.pump();
    await tester.ensureVisible(find.byKey(_submitKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_submitKey));
    await tester.pumpAndSettle();
    expect(controller.isUnlocked, isTrue);
    expect(store.readCount, 1);

    await controller.lock();
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpAndSettle();
  });

  test('native handler uses a single Keychain evaluation, no policy call', () {
    final source = File('ios/Runner/AppDelegate.swift').readAsStringSync();

    // The regression: evaluating the policy separately and then querying
    // the Keychain presented Face ID twice. The read path must rely on the
    // single SecItemCopyMatching ACL evaluation instead.
    expect(source.contains('.evaluatePolicy('), isFalse);
    // Exactly two Keychain reads remain: the attribute-only cache probe
    // (no prompt) and the actual gated read.
    expect('SecItemCopyMatching('.allMatches(source), hasLength(2));
    expect(source.contains('kSecUseAuthenticationContext'), isTrue);
    // Strong-biometric policy preserved: no passcode fallback flag.
    expect(source.contains('.biometryCurrentSet'), isTrue);
    expect(source.contains('.userPresence'), isFalse);
    expect(source.contains('deviceOwnerAuthenticationWithBiometrics'), isTrue);
  });

  test('launch probe checks the marker, never the gated item', () {
    final source = File('ios/Runner/AppDelegate.swift').readAsStringSync();

    // Regression: hasWrappedDekCache used to probe the biometry-gated item
    // itself at bootstrap. Matching an ACL-protected item evaluates its
    // access control, so Face ID appeared on app launch before any tap.
    final probeStart = source.indexOf('private func hasWrappedDekCache');
    expect(probeStart, isNonNegative);
    final probeEnd = source.indexOf('\n  private func', probeStart + 1);
    final probe = source.substring(probeStart, probeEnd);
    expect(probe.contains('markerQuery'), isTrue);
    expect(probe.contains('keyStoreQuery'), isFalse);

    // The marker is written alongside the gated item and removed with it,
    // and carries no secret (a single placeholder byte).
    expect(source.contains('wrapped_dek_present'), isTrue);
    expect(source.contains('SecItemDelete(markerQuery'), isTrue);
  });
}

VaultController _buildController(_CountingDeviceKeyStore store) {
  return VaultController(
    repository: _MemoryVaultRepository(),
    cryptoService: _FastCryptoService(),
    importExportService: _NoopImportExportService(),
    deviceKeyStore: store,
    passwordGeneratorService: PasswordGeneratorService(random: Random(1)),
    clipboardService: _MemoryClipboardService(),
  );
}

class _CountingDeviceKeyStore implements DeviceKeyStore {
  _CountingDeviceKeyStore({required this.supported});

  final bool supported;
  Uint8List? storedBytes;
  int readCount = 0;
  bool returnNullOnRead = false;

  @override
  Future<void> clear() async {
    storedBytes = null;
  }

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> hasWrappedDekCache() async => storedBytes != null;

  @override
  Future<Uint8List?> readWrappedDek() async {
    readCount++;
    return returnNullOnRead ? null : storedBytes;
  }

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
