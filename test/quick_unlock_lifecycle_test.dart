import 'dart:async';
import 'dart:convert';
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
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'biometric prompt focus loss during enable does not lock the vault',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.reset);

      final store = _GatedDeviceKeyStore();
      final controller = VaultController(
        repository: _MemoryVaultRepository(),
        cryptoService: _FastCryptoService(),
        importExportService: _NoopImportExportService(),
        deviceKeyStore: store,
        passwordGeneratorService: PasswordGeneratorService(random: Random(1)),
        clipboardService: _MemoryClipboardService(),
      );
      addTearDown(controller.dispose);
      await controller.bootstrap();
      await controller.createVault('master-pass');

      await tester.pumpWidget(CipherbookPrismApp(controller: controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('工具').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('prism-tools-quick-unlock')));
      await tester.pumpAndSettle();

      // Start enabling; the fake native store stays "in the prompt".
      await tester.tap(find.byKey(const ValueKey('prism-quick-unlock-enable')));
      await tester.pump();
      expect(store.storeEntered.future, completes);
      await store.storeEntered.future;

      // The system biometric prompt takes focus: the activity pauses.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();

      // The vault must not lock itself out from under the prompt, and the
      // dialog must not be popped into a stuck barrier/grey screen.
      expect(controller.isUnlocked, isTrue);
      expect(
        find.byKey(const ValueKey('prism-quick-unlock-dialog')),
        findsOneWidget,
      );

      // Prompt dismissed: the activity resumes (paused -> hidden ->
      // inactive -> resumed, the only valid transition chain) while the
      // external operation is still completing.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      store.releaseStore();
      await tester.pumpAndSettle();

      expect(controller.isUnlocked, isTrue);
      expect(controller.quickUnlockEnabled, isTrue);
      expect(
        find.byKey(const ValueKey('prism-quick-unlock-cold-start')),
        findsOneWidget,
      );

      await controller.lock();
      debugDefaultTargetPlatformOverride = null;
      await tester.pumpAndSettle();
    },
  );
}

class _GatedDeviceKeyStore implements DeviceKeyStore {
  final storeEntered = Completer<void>();
  final _gate = Completer<void>();
  Uint8List? storedBytes;

  void releaseStore() {
    if (!_gate.isCompleted) {
      _gate.complete();
    }
  }

  @override
  Future<bool> isSupported() async => true;

  @override
  Future<bool> hasWrappedDekCache() async => storedBytes != null;

  @override
  Future<void> storeWrappedDek(Uint8List wrappedDekBytes) async {
    if (!storeEntered.isCompleted) {
      storeEntered.complete();
    }
    await _gate.future;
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
