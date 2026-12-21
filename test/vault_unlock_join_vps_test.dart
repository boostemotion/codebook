import 'dart:convert';
import 'dart:math';

import 'package:cipherbook/models/vault_models.dart';
import 'package:cipherbook/presentation/app/cipherbook_prism_app.dart';
import 'package:cipherbook/services/clipboard_service.dart';
import 'package:cipherbook/services/crypto_service.dart';
import 'package:cipherbook/services/device_identity_service.dart';
import 'package:cipherbook/services/device_key_store.dart';
import 'package:cipherbook/services/import_export_service.dart';
import 'package:cipherbook/services/password_generator_service.dart';
import 'package:cipherbook/services/vault_repository.dart';
import 'package:cipherbook/state/vault_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _joinButtonKey = ValueKey('prism-unlock-join-vps');
const _joinServerKey = ValueKey('prism-unlock-join-vps-server');
const _joinPairingKey = ValueKey('prism-unlock-join-vps-pairing-code');
const _joinPasswordKey = ValueKey('prism-unlock-join-vps-password');
const _joinSubmitKey = ValueKey('prism-unlock-join-vps-submit');

void main() {
  testWidgets('no local vault shows the join-existing-VPS action', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);

    final controller = _JoinVpsController();
    addTearDown(controller.dispose);
    await controller.bootstrap();

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();

    expect(controller.canCreateVault, isTrue);
    expect(find.byKey(_joinButtonKey), findsOneWidget);
    expect(find.text('从已有 VPS 同步'), findsOneWidget);
  });

  testWidgets('existing locked vault does not show the join action', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);

    final controller = _JoinVpsController();
    addTearDown(controller.dispose);
    await controller.bootstrap();
    await controller.createVault('master-pass');
    await controller.lock();

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();

    expect(controller.canCreateVault, isFalse);
    expect(find.byKey(_joinButtonKey), findsNothing);
  });

  testWidgets('join flow creates the local vault then pairs with it', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);

    _mockDeviceNameChannel(tester, 'Studio Workstation');

    final controller = _JoinVpsController();
    addTearDown(controller.dispose);
    await controller.bootstrap();

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_joinButtonKey));
    await tester.pumpAndSettle();

    expect(find.text('Studio Workstation'), findsOneWidget);
    await tester.enterText(
      find.byKey(_joinServerKey),
      'https://sync.example.com',
    );
    await tester.enterText(find.byKey(_joinPairingKey), '123456');
    await tester.enterText(find.byKey(_joinPasswordKey), 'master-pass');
    await tester.tap(find.byKey(_joinSubmitKey));
    await tester.pumpAndSettle();

    expect(controller.events, ['createVault', 'pairRemoteSync']);
    expect(controller.joinedBaseUri, Uri.parse('https://sync.example.com'));
    expect(controller.joinedPairingCode, '123456');
    expect(controller.joinedPassword, 'master-pass');
    expect(controller.joinedDeviceName, 'Studio Workstation');
    // Local vault was created with the same password and the app opened.
    expect(controller.canCreateVault, isFalse);
    expect(controller.isUnlocked, isTrue);
    expect(find.byKey(_joinSubmitKey), findsNothing);
    expect(find.byKey(const ValueKey('prism-master-password')), findsNothing);
    await controller.lock();
    await tester.pump();
  });

  testWidgets('device name falls back when the identity channel is empty', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    // An unmocked channel never completes in widget tests, so simulate an
    // unavailable name by returning null from the handler.
    _mockDeviceNameChannel(tester, null);

    final controller = _JoinVpsController();
    addTearDown(controller.dispose);
    await controller.bootstrap();

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_joinButtonKey));
    await tester.pumpAndSettle();

    expect(find.text(fallbackDeviceName()), findsWidgets);
    await tester.enterText(
      find.byKey(_joinServerKey),
      'https://sync.example.com',
    );
    await tester.enterText(find.byKey(_joinPairingKey), '123456');
    await tester.enterText(find.byKey(_joinPasswordKey), 'master-pass');
    await tester.tap(find.byKey(_joinSubmitKey));
    await tester.pumpAndSettle();

    expect(controller.joinedDeviceName, fallbackDeviceName());
    await controller.lock();
    await tester.pump();
  });

  testWidgets('pairing failure keeps the created local vault', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    _mockDeviceNameChannel(tester, 'Test Device');

    final controller = _JoinVpsController(pairError: StateError('服务器不可达'));
    addTearDown(controller.dispose);
    await controller.bootstrap();

    await tester.pumpWidget(CipherbookPrismApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_joinButtonKey));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(_joinServerKey),
      'https://sync.example.com',
    );
    await tester.enterText(find.byKey(_joinPairingKey), '123456');
    await tester.enterText(find.byKey(_joinPasswordKey), 'master-pass');
    await tester.tap(find.byKey(_joinSubmitKey));
    await tester.pumpAndSettle();

    expect(controller.events, ['createVault', 'pairRemoteSync']);
    // The local vault survives the failed pairing and stays unlocked.
    expect(controller.canCreateVault, isFalse);
    expect(controller.isUnlocked, isTrue);
    // The dialog stays open with an actionable error instead of a success.
    expect(find.byKey(_joinSubmitKey), findsOneWidget);
    final error = tester
        .widget<Text>(find.byKey(const ValueKey('prism-unlock-join-vps-error')))
        .data!;
    expect(error, contains('本地密码库已创建并保留'));
    expect(error, contains('服务器不可达'));
    expect(error, contains('设备同步'));
    await controller.lock();
    await tester.pump();
  });
}

void _mockDeviceNameChannel(WidgetTester tester, String? name) {
  const channel = MethodChannel(MethodChannelDeviceIdentityService.channelName);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
        return call.method == 'getName' ? name : null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );
}

class _JoinVpsController extends VaultController {
  _JoinVpsController({this.pairError})
    : super(
        repository: _MemoryVaultRepository(),
        cryptoService: _FastCryptoService(),
        importExportService: _NoopImportExportService(),
        deviceKeyStore: _MemoryDeviceKeyStore(),
        passwordGeneratorService: PasswordGeneratorService(random: Random(1)),
        clipboardService: _MemoryClipboardService(),
      );

  final Object? pairError;
  final List<String> events = [];
  Uri? joinedBaseUri;
  String? joinedPairingCode;
  String? joinedPassword;
  String? joinedDeviceName;

  @override
  Future<VaultOperationResult> createVault(String password) {
    events.add('createVault');
    return super.createVault(password);
  }

  @override
  Future<VaultOperationResult> pairRemoteSync({
    required Uri baseUri,
    required String pairingCode,
    required String password,
    required String deviceName,
  }) async {
    events.add('pairRemoteSync');
    joinedBaseUri = baseUri;
    joinedPairingCode = pairingCode;
    joinedPassword = password;
    joinedDeviceName = deviceName;
    if (pairError != null) {
      return VaultOperationResult(error: pairError);
    }
    return const VaultOperationResult.success();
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
