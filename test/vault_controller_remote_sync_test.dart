import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cipherbook/models/remote_sync_models.dart';
import 'package:cipherbook/models/vault_models.dart';
import 'package:cipherbook/models/vps_update_models.dart';
import 'package:cipherbook/services/clipboard_service.dart';
import 'package:cipherbook/services/crypto_service.dart';
import 'package:cipherbook/services/device_key_store.dart';
import 'package:cipherbook/services/import_export_service.dart';
import 'package:cipherbook/services/password_generator_service.dart';
import 'package:cipherbook/services/remote_sync_client.dart';
import 'package:cipherbook/services/remote_sync_crypto_service.dart';
import 'package:cipherbook/services/remote_sync_service.dart';
import 'package:cipherbook/services/remote_sync_state_store.dart';
import 'package:cipherbook/services/vault_repository.dart';
import 'package:cipherbook/services/vps_release_service.dart';
import 'package:cipherbook/state/vault_controller.dart';

void main() {
  test(
    'controllers pair, merge both ways, reject a failed local save and revoke',
    () async {
      final server = _MemoryRemoteServer();
      final windowsRepository = _MemoryVaultRepository();
      final androidRepository = _MemoryVaultRepository();
      final windows = _controller(
        server: server,
        repository: windowsRepository,
        deviceKeyStore: _MemoryDeviceKeyStore(),
      );
      final android = _controller(
        server: server,
        repository: androidRepository,
        deviceKeyStore: _MemoryDeviceKeyStore(),
      );
      addTearDown(() {
        windows.dispose();
        android.dispose();
      });

      await windows.bootstrap();
      await android.bootstrap();
      expect((await windows.createVault('shared-password')).succeeded, isTrue);
      expect((await android.createVault('shared-password')).succeeded, isTrue);
      await windows.addOrUpdateItem(
        title: 'Windows entry',
        username: 'windows',
        password: 'secret-a',
        url: '',
        notes: '',
        tags: const [],
      );

      final configured = await windows.configureRemoteSync(
        baseUri: _baseUri,
        bootstrapToken: _MemoryRemoteServer.bootstrapToken,
        password: 'shared-password',
        displayName: 'Shared Vault',
        deviceName: 'Windows',
      );
      expect(configured.succeeded, isTrue, reason: windows.message);
      expect(windows.remoteSyncReady, isTrue);
      expect(server.head.revision, 1);

      final pairing = await windows.createRemotePairingCode();
      expect(pairing, isNotNull);
      final paired = await android.pairRemoteSync(
        baseUri: _baseUri,
        pairingCode: pairing!.code,
        password: 'shared-password',
        deviceName: 'Android',
      );
      expect(paired.succeeded, isTrue, reason: android.message);
      expect(
        android.vaultData.activeItems.map((item) => item.title),
        contains('Windows entry'),
      );
      final headBeforeB = server.head.revision;

      await android.addOrUpdateItem(
        title: 'Android entry',
        username: 'android',
        password: 'secret-b',
        url: '',
        notes: '',
        tags: const [],
      );
      expect((await android.syncRemote()).succeeded, isTrue);
      expect(server.head.revision, headBeforeB + 1);

      await windows.addOrUpdateItem(
        title: 'Windows follow-up',
        username: 'windows',
        password: 'secret-c',
        url: '',
        notes: '',
        tags: const [],
      );
      final headBeforeFailedSave = server.head.revision;
      windowsRepository.failNextSave = true;
      final failedSave = await windows.syncRemote();
      expect(failedSave.succeeded, isFalse);
      expect(server.head.revision, headBeforeFailedSave);
      expect(
        windows.vaultData.activeItems.map((item) => item.title),
        isNot(contains('Android entry')),
      );

      final merged = await windows.syncRemote();
      expect(merged.succeeded, isTrue, reason: windows.message);
      expect(windows.vaultData.activeItems.map((item) => item.title).toSet(), {
        'Windows entry',
        'Android entry',
        'Windows follow-up',
      });
      expect((await android.syncRemote()).succeeded, isTrue);
      expect(
        android.vaultData.activeItems.map((item) => item.title).toSet(),
        windows.vaultData.activeItems.map((item) => item.title).toSet(),
      );

      final devices = await windows.listRemoteDevices();
      expect(devices, hasLength(2));
      final androidDevice = devices!.singleWhere(
        (device) => device.name == 'Android',
      );
      // Wrong master password must not revoke anything.
      final wrongPasswordAttempt = await windows.revokeRemoteDevice(
        deviceId: androidDevice.id,
        password: 'wrong-password',
      );
      expect(wrongPasswordAttempt.succeeded, isFalse);
      expect(windows.remoteSyncError, contains('主密码不正确'));
      expect(await windows.listRemoteDevices(), hasLength(2));

      expect(
        (await windows.revokeRemoteDevice(
          deviceId: androidDevice.id,
          password: 'shared-password',
        )).succeeded,
        isTrue,
      );
      final localTitles = android.vaultData.activeItems
          .map((item) => item.title)
          .toSet();
      final revokedSync = await android.syncRemote();
      expect(revokedSync.succeeded, isFalse);
      expect(
        android.vaultData.activeItems.map((item) => item.title).toSet(),
        localTitles,
      );
    },
  );

  test('quick unlock restores the device-local remote sync key', () async {
    final server = _MemoryRemoteServer();
    final repository = _MemoryVaultRepository();
    final deviceKeyStore = _MemoryDeviceKeyStore();
    final controller = _controller(
      server: server,
      repository: repository,
      deviceKeyStore: deviceKeyStore,
    );
    addTearDown(controller.dispose);

    await controller.bootstrap();
    expect((await controller.createVault('shared-password')).succeeded, isTrue);
    await controller.addOrUpdateItem(
      title: 'Before lock',
      username: 'user',
      password: 'secret',
      url: '',
      notes: '',
      tags: const [],
    );
    expect(
      (await controller.configureRemoteSync(
        baseUri: _baseUri,
        bootstrapToken: _MemoryRemoteServer.bootstrapToken,
        password: 'shared-password',
        displayName: 'Shared Vault',
        deviceName: 'Windows',
      )).succeeded,
      isTrue,
    );
    expect((await controller.enableQuickUnlock()).succeeded, isTrue);

    await controller.lock();
    expect(controller.remoteSyncConfigured, isFalse);
    expect((await controller.unlockWithQuickUnlock()).succeeded, isTrue);
    expect(controller.remoteSyncConfigured, isTrue);
    expect(controller.remoteSyncReady, isTrue);

    await controller.addOrUpdateItem(
      title: 'After quick unlock',
      username: 'user',
      password: 'secret',
      url: '',
      notes: '',
      tags: const [],
    );
    final synced = await controller.syncRemote();
    expect(synced.succeeded, isTrue, reason: controller.message);
    expect(controller.remoteSyncLastResult?.uploaded, isTrue);
    expect(server.head.revision, 2);

    final changed = await controller.changeMasterPassword(
      oldPassword: 'shared-password',
      newPassword: 'new-shared-password',
    );
    expect(changed.succeeded, isTrue, reason: controller.message);
    await controller.lock();
    expect((await controller.unlock('new-shared-password')).succeeded, isTrue);
    expect(controller.remoteSyncConfigured, isTrue);
    expect(controller.remoteSyncReady, isTrue);
    expect(server._envelope!.envelopeRevision, 2);
    final rotatedCrypto = RemoteSyncCryptoService(
      keyDeriver: _testRemoteKeyDeriver,
    );
    final rotatedKey = await rotatedCrypto.openKeyEnvelope(
      envelope: server._envelope!,
      password: 'new-shared-password',
    );
    expect(rotatedKey.keyGeneration, 1);
    await expectLater(
      rotatedCrypto.openKeyEnvelope(
        envelope: server._envelope!,
        password: 'shared-password',
      ),
      throwsA(isA<RemoteSyncCryptoException>()),
    );
  });

  test('refreshes the current remote device name in place', () async {
    final server = _MemoryRemoteServer();
    final controller = _controller(
      server: server,
      repository: _MemoryVaultRepository(),
      deviceKeyStore: _MemoryDeviceKeyStore(),
    );
    addTearDown(controller.dispose);

    await controller.bootstrap();
    expect((await controller.createVault('shared-password')).succeeded, isTrue);
    expect(
      (await controller.configureRemoteSync(
        baseUri: _baseUri,
        bootstrapToken: _MemoryRemoteServer.bootstrapToken,
        password: 'shared-password',
        displayName: 'Shared Vault',
        deviceName: 'Windows',
      )).succeeded,
      isTrue,
    );

    await controller.refreshRemoteDeviceName('Studio Workstation');

    expect(controller.remoteSyncAccount?.deviceName, 'Studio Workstation');
    final devices = await controller.listRemoteDevices();
    expect(devices?.single.name, 'Studio Workstation');
    expect(server._devices, hasLength(1));
  });

  test(
    'retries a remote device name update after a temporary failure',
    () async {
      final server = _MemoryRemoteServer()..failDeviceRename = true;
      final controller = _controller(
        server: server,
        repository: _MemoryVaultRepository(),
        deviceKeyStore: _MemoryDeviceKeyStore(),
      );
      addTearDown(controller.dispose);

      await controller.bootstrap();
      expect(
        (await controller.createVault('shared-password')).succeeded,
        isTrue,
      );
      expect(
        (await controller.configureRemoteSync(
          baseUri: _baseUri,
          bootstrapToken: _MemoryRemoteServer.bootstrapToken,
          password: 'shared-password',
          displayName: 'Shared Vault',
          deviceName: 'Android',
        )).succeeded,
        isTrue,
      );

      await controller.refreshRemoteDeviceName('OPPO PLK110');

      expect(controller.remoteSyncAccount?.deviceName, 'OPPO PLK110');
      expect(server._devices.single.name, 'Android');

      server.failDeviceRename = false;
      await controller.refreshRemoteDeviceName('OPPO PLK110');

      expect(server.renameCalls, 2);
      expect(server._devices.single.name, 'OPPO PLK110');
    },
  );

  test('locking during a remote request stops before any upload', () async {
    final server = _MemoryRemoteServer();
    final controller = _controller(
      server: server,
      repository: _MemoryVaultRepository(),
      deviceKeyStore: _MemoryDeviceKeyStore(),
    );
    addTearDown(controller.dispose);

    await controller.bootstrap();
    expect((await controller.createVault('shared-password')).succeeded, isTrue);
    await controller.addOrUpdateItem(
      title: 'Initial entry',
      username: 'user',
      password: 'secret',
      url: '',
      notes: '',
      tags: const [],
    );
    expect(
      (await controller.configureRemoteSync(
        baseUri: _baseUri,
        bootstrapToken: _MemoryRemoteServer.bootstrapToken,
        password: 'shared-password',
        displayName: 'Shared Vault',
        deviceName: 'Windows',
      )).succeeded,
      isTrue,
    );
    await controller.addOrUpdateItem(
      title: 'Pending local entry',
      username: 'user',
      password: 'secret',
      url: '',
      notes: '',
      tags: const [],
    );
    final uploadsBefore = server.uploadCalls;
    server.blockNextHeadRequest();

    final pending = controller.syncRemote();
    await server.headRequestStarted;
    await controller.lock();
    server.releaseBlockedHeadRequest();
    final result = await pending;

    expect(result.succeeded, isFalse);
    expect(server.uploadCalls, uploadsBefore);
    expect(server.head.revision, 1);
  });

  test('checks the deployed and latest stable VPS versions', () async {
    final server = _MemoryRemoteServer()
      ..serverInfo = const RemoteSyncServerInfo(
        name: 'cipherbookd-test',
        version: '0.1.0',
        protocolVersion: remoteSyncProtocolVersion,
        maxBlobBytes: remoteSyncMaxDocumentBytes,
      );
    final releaseProvider = _FakeVpsReleaseProvider(
      const VpsReleaseInfo(
        tagName: 'vps-v0.2.0',
        version: '0.2.0',
        pageUrl:
            'https://github.com/boostemotion/codebook/releases/tag/vps-v0.2.0',
      ),
    );
    final controller = _controller(
      server: server,
      repository: _MemoryVaultRepository(),
      deviceKeyStore: _MemoryDeviceKeyStore(),
      vpsReleaseProvider: releaseProvider,
    );
    addTearDown(controller.dispose);

    await controller.bootstrap();
    expect((await controller.createVault('shared-password')).succeeded, isTrue);
    expect(
      (await controller.configureRemoteSync(
        baseUri: _baseUri,
        bootstrapToken: _MemoryRemoteServer.bootstrapToken,
        password: 'shared-password',
        displayName: 'Shared Vault',
        deviceName: 'Windows',
      )).succeeded,
      isTrue,
    );

    final available = await controller.checkVpsUpdate();
    expect(available.phase, VpsUpdatePhase.updateAvailable);
    expect(available.serverVersion, '0.1.0');
    expect(available.latestVersion, '0.2.0');

    server.serverInfo = const RemoteSyncServerInfo(
      name: 'cipherbookd-test',
      version: '0.2.0',
      protocolVersion: remoteSyncProtocolVersion,
      maxBlobBytes: remoteSyncMaxDocumentBytes,
    );
    final current = await controller.checkVpsUpdate();
    expect(current.phase, VpsUpdatePhase.upToDate);
    expect(controller.vpsUpdateState.phase, VpsUpdatePhase.upToDate);
  });
}

final Uri _baseUri = Uri.parse('http://127.0.0.1:8787');

VaultController _controller({
  required _MemoryRemoteServer server,
  required _MemoryVaultRepository repository,
  required _MemoryDeviceKeyStore deviceKeyStore,
  VpsReleaseProvider? vpsReleaseProvider,
}) {
  final remoteCrypto = RemoteSyncCryptoService(
    keyDeriver: _testRemoteKeyDeriver,
  );
  return VaultController(
    repository: repository,
    cryptoService: CryptoService(),
    importExportService: _NoopImportExportService(),
    deviceKeyStore: deviceKeyStore,
    passwordGeneratorService: PasswordGeneratorService(random: Random(4)),
    clipboardService: _MemoryClipboardService(),
    vpsReleaseProvider: vpsReleaseProvider ?? _FakeVpsReleaseProvider(null),
    remoteSyncService: RemoteSyncService(
      stateStore: MemoryRemoteSyncStateStore(),
      cryptoService: remoteCrypto,
      apiFactory: (_) => server,
    ),
  );
}

Future<Uint8List> _testRemoteKeyDeriver(String password, KdfConfig kdf) async {
  final hash = await Sha256().hash(
    utf8.encode(
      'cipherbook-controller-remote-test:$password:'
      '${base64Encode(kdf.salt)}:${kdf.memoryKiB}:'
      '${kdf.iterations}:${kdf.parallelism}',
    ),
  );
  return Uint8List.fromList(hash.bytes);
}

class _MemoryRemoteServer implements RemoteSyncApi {
  static const String bootstrapToken = 'bootstrap-token';
  static const String accountId = 'acct_controller_remote';
  static const String _pairingCode = 'pairing-code-controller-test';

  final List<RemoteSyncDevice> _devices = [];
  final Map<int, Uint8List> _revisions = {};
  final Map<int, String> _parentHashes = {};
  RemoteSyncKeyEnvelope? _envelope;
  Uint8List? _rotationVerifier;
  int _nextDevice = 1;
  int uploadCalls = 0;
  int renameCalls = 0;
  bool failDeviceRename = false;
  RemoteSyncHead head = RemoteSyncHead.empty;
  RemoteSyncServerInfo serverInfo = const RemoteSyncServerInfo(
    name: 'cipherbookd-test',
    version: 'test',
    protocolVersion: remoteSyncProtocolVersion,
    maxBlobBytes: remoteSyncMaxDocumentBytes,
  );
  Completer<void>? _headGate;
  Completer<void>? _headStarted;

  Future<void> get headRequestStarted => _headStarted!.future;

  void blockNextHeadRequest() {
    _headGate = Completer<void>();
    _headStarted = Completer<void>();
  }

  void releaseBlockedHeadRequest() {
    _headGate?.complete();
    _headGate = null;
    _headStarted = null;
  }

  @override
  Future<RemoteSyncServerInfo> getServerInfo() async => serverInfo;

  @override
  Future<RemoteSyncBootstrapResult> bootstrap({
    required String bootstrapToken,
    required String displayName,
    required String deviceName,
    required RemoteSyncKeyEnvelope keyEnvelope,
    required Uint8List rotationVerifier,
  }) async {
    if (bootstrapToken != _MemoryRemoteServer.bootstrapToken) {
      throw const RemoteSyncHttpException(
        statusCode: 403,
        code: 'invalid_bootstrap_token',
        message: 'invalid bootstrap token',
      );
    }
    if (_envelope != null) {
      throw const RemoteSyncHttpException(
        statusCode: 409,
        code: 'account_exists',
        message: 'account exists',
      );
    }
    _envelope = keyEnvelope;
    _rotationVerifier = Uint8List.fromList(rotationVerifier);
    final device = _newDevice(deviceName);
    return RemoteSyncBootstrapResult(
      accountId: accountId,
      device: device,
      deviceToken: _tokenFor(device.id),
    );
  }

  @override
  Future<RemoteSyncKeyEnvelope> getKeyEnvelope(String deviceToken) async {
    _authorize(deviceToken);
    return _envelope!;
  }

  @override
  Future<RemoteSyncKeyEnvelope> rotateKeyEnvelope({
    required String deviceToken,
    required int expectedEnvelopeRevision,
    required Uint8List rotationVerifier,
    required RemoteSyncKeyEnvelope keyEnvelope,
  }) async {
    _authorize(deviceToken);
    if (_envelope!.envelopeRevision != expectedEnvelopeRevision) {
      throw const RemoteSyncHttpException(
        statusCode: 409,
        code: 'key_envelope_conflict',
        message: 'envelope revision conflict',
      );
    }
    if (!_sameBytes(_rotationVerifier!, rotationVerifier)) {
      throw const RemoteSyncHttpException(
        statusCode: 403,
        code: 'invalid_key_rotation_verifier',
        message: 'rotation verifier is invalid',
      );
    }
    _envelope = keyEnvelope;
    return keyEnvelope;
  }

  @override
  Future<RemoteSyncPairing> createPairing(String deviceToken) async {
    _authorize(deviceToken);
    return RemoteSyncPairing(
      id: 'pair_controller',
      code: _pairingCode,
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 10)),
    );
  }

  @override
  Future<RemoteSyncClaimResult> claimPairing({
    required String code,
    required String deviceName,
  }) async {
    if (code != _pairingCode) {
      throw const RemoteSyncHttpException(
        statusCode: 422,
        code: 'invalid_pairing_code',
        message: 'invalid pairing code',
      );
    }
    final device = _newDevice(deviceName);
    return RemoteSyncClaimResult(
      accountId: accountId,
      device: device,
      deviceToken: _tokenFor(device.id),
    );
  }

  @override
  Future<RemoteSyncDevice> updateCurrentDeviceName({
    required String deviceToken,
    required String deviceName,
  }) async {
    renameCalls++;
    if (failDeviceRename) {
      throw const RemoteSyncHttpException(
        statusCode: 404,
        code: 'not_found',
        message: 'rename endpoint is unavailable',
      );
    }
    final requester = _authorize(deviceToken);
    final index = _devices.indexWhere((device) => device.id == requester.id);
    final updated = requester.copyWith(name: deviceName);
    _devices[index] = updated;
    return updated;
  }

  @override
  Future<List<RemoteSyncDevice>> listDevices(String deviceToken) async {
    _authorize(deviceToken);
    return List.unmodifiable(_devices);
  }

  @override
  Future<void> revokeDevice({
    required String deviceToken,
    required String deviceId,
  }) async {
    final requester = _authorize(deviceToken);
    if (requester.id == deviceId) {
      throw const RemoteSyncHttpException(
        statusCode: 409,
        code: 'cannot_revoke_current_device',
        message: 'cannot revoke current device',
      );
    }
    final index = _devices.indexWhere((device) => device.id == deviceId);
    if (index < 0) {
      throw const RemoteSyncHttpException(
        statusCode: 404,
        code: 'device_not_found',
        message: 'device not found',
      );
    }
    final device = _devices[index];
    _devices[index] = RemoteSyncDevice(
      id: device.id,
      name: device.name,
      status: 'revoked',
      createdAt: device.createdAt,
      lastSeenAt: device.lastSeenAt,
      revokedAt: DateTime.now().toUtc(),
    );
  }

  @override
  Future<RemoteSyncHead> getHead(String deviceToken) async {
    _authorize(deviceToken);
    final gate = _headGate;
    if (gate != null) {
      _headStarted!.complete();
      await gate.future;
    }
    _authorize(deviceToken);
    return head;
  }

  @override
  Future<RemoteSyncRevision> downloadRevision({
    required String deviceToken,
    required int revision,
  }) async {
    _authorize(deviceToken);
    final bytes = _revisions[revision];
    if (bytes == null) {
      throw const RemoteSyncHttpException(
        statusCode: 404,
        code: 'revision_not_found',
        message: 'revision not found',
      );
    }
    return RemoteSyncRevision(
      bytes: bytes,
      revision: revision,
      hash: await _hash(bytes),
      parentHash: _parentHashes[revision]!,
    );
  }

  @override
  Future<RemoteSyncHead> uploadRevision({
    required String deviceToken,
    required int revision,
    required int baseRevision,
    required String parentHash,
    required Uint8List bytes,
    String? idempotencyKey,
  }) async {
    _authorize(deviceToken);
    uploadCalls++;
    if (baseRevision != head.revision || parentHash != head.hash) {
      throw RemoteSyncConflictException(
        code: 'revision_conflict',
        message: 'head changed',
        head: head,
      );
    }
    if (revision != head.revision + 1) {
      throw const RemoteSyncHttpException(
        statusCode: 422,
        code: 'invalid_revision',
        message: 'invalid revision',
      );
    }
    _revisions[revision] = Uint8List.fromList(bytes);
    _parentHashes[revision] = parentHash;
    head = RemoteSyncHead(
      revision: revision,
      hash: await _hash(bytes),
      updatedAt: DateTime.now().toUtc(),
    );
    return head;
  }

  RemoteSyncDevice _newDevice(String name) {
    final now = DateTime(2026, 11, 16, 8, _nextDevice);
    final device = RemoteSyncDevice(
      id: 'dev_${_nextDevice++}',
      name: name,
      status: 'active',
      createdAt: now,
      lastSeenAt: now,
    );
    _devices.add(device);
    return device;
  }

  RemoteSyncDevice _authorize(String token) {
    for (final device in _devices) {
      if (_tokenFor(device.id) == token && device.status == 'active') {
        return device;
      }
    }
    throw const RemoteSyncHttpException(
      statusCode: 401,
      code: 'invalid_device_token',
      message: 'invalid device token',
    );
  }

  String _tokenFor(String deviceId) =>
      'cbdev_controller_test_${deviceId.padRight(48, 'x')}';

  Future<String> _hash(List<int> bytes) async {
    final hash = await Sha256().hash(bytes);
    return hash.bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }
}

class _MemoryVaultRepository extends VaultRepository {
  EncryptedVaultDocument? document;
  bool failNextSave = false;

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
    if (failNextSave) {
      failNextSave = false;
      throw StateError('synthetic local save failure');
    }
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
  Future<bool> hasWrappedDekCache() async => storedBytes != null;

  @override
  Future<bool> isSupported() async => true;

  @override
  Future<Uint8List?> readWrappedDek() async => storedBytes;

  @override
  Future<void> storeWrappedDek(Uint8List wrappedDekBytes) async {
    storedBytes = Uint8List.fromList(wrappedDekBytes);
  }
}

class _NoopImportExportService extends ImportExportService {
  @override
  Future<String?> pickExportPath() async => null;

  @override
  Future<String?> pickImportPath() async => null;
}

class _MemoryClipboardService extends ClipboardService {
  @override
  Future<void> clearIfOwned() async {}

  @override
  Future<void> copyText(
    String text, {
    Duration clearAfter = const Duration(seconds: 30),
  }) async {}
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) {
    return false;
  }
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) {
      return false;
    }
  }
  return true;
}

class _FakeVpsReleaseProvider implements VpsReleaseProvider {
  _FakeVpsReleaseProvider(this.release);

  final VpsReleaseInfo? release;

  @override
  Future<VpsReleaseInfo?> latestStableRelease() async => release;
}
