import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cipherbook/models/remote_sync_models.dart';
import 'package:cipherbook/models/vault_models.dart';
import 'package:cipherbook/services/remote_sync_client.dart';
import 'package:cipherbook/services/remote_sync_crypto_service.dart';
import 'package:cipherbook/services/remote_sync_service.dart';
import 'package:cipherbook/services/remote_sync_state_store.dart';

void main() {
  test(
    'two clients merge independent changes through the remote server',
    () async {
      final server = _MemoryRemoteSyncServer();
      final crypto = _testCrypto();
      final serviceA = _service(server, crypto);
      final tokenKeyA = _key(1);
      final unlockedA = await serviceA.createAccount(
        baseUri: _baseUri,
        bootstrapToken: 'bootstrap-token',
        password: 'shared-master-password',
        displayName: 'Shared Vault',
        deviceName: 'Windows',
        tokenWrappingKey: tokenKeyA,
      );
      var vaultA = _vaultWithTitles(const ['Windows entry']);
      var accountA = unlockedA.account;

      final first = await serviceA.synchronize(
        account: accountA,
        keyMaterial: unlockedA.keyMaterial,
        tokenWrappingKey: tokenKeyA,
        localVault: vaultA,
        saveLocal: (vault) async {
          vaultA = vault;
        },
      );
      expect(first.uploaded, isTrue);
      accountA = first.account;

      final pairing = await serviceA.createPairingCode(accountA);
      final serviceB = _service(server, crypto);
      final tokenKeyB = _key(2);
      final unlockedB = await serviceB.pairAccount(
        baseUri: _baseUri,
        pairingCode: pairing.code,
        password: 'shared-master-password',
        deviceName: 'Android',
        tokenWrappingKey: tokenKeyB,
      );
      var vaultB = VaultData.empty();
      final paired = await serviceB.synchronize(
        account: unlockedB.account,
        keyMaterial: unlockedB.keyMaterial,
        tokenWrappingKey: tokenKeyB,
        localVault: vaultB,
        saveLocal: (vault) async {
          vaultB = vault;
        },
      );
      expect(paired.localUpdated, isTrue);
      expect(
        vaultB.activeItems.map((item) => item.title),
        contains('Windows entry'),
      );

      vaultB = _withExtraItem(vaultB, 'Android entry');
      final uploadedB = await serviceB.synchronize(
        account: paired.account,
        keyMaterial: unlockedB.keyMaterial,
        tokenWrappingKey: tokenKeyB,
        localVault: vaultB,
        saveLocal: (vault) async {
          vaultB = vault;
        },
      );
      expect(uploadedB.uploaded, isTrue);

      vaultA = _withExtraItem(vaultA, 'Windows follow-up');
      final mergedA = await serviceA.synchronize(
        account: accountA,
        keyMaterial: unlockedA.keyMaterial,
        tokenWrappingKey: tokenKeyA,
        localVault: vaultA,
        saveLocal: (vault) async {
          vaultA = vault;
        },
      );
      expect(mergedA.uploaded, isTrue);

      final finalB = await serviceB.synchronize(
        account: uploadedB.account,
        keyMaterial: unlockedB.keyMaterial,
        tokenWrappingKey: tokenKeyB,
        localVault: vaultB,
        saveLocal: (vault) async {
          vaultB = vault;
        },
      );
      expect(finalB.downloaded, isTrue);

      final titlesA = vaultA.activeItems.map((item) => item.title).toSet();
      final titlesB = vaultB.activeItems.map((item) => item.title).toSet();
      expect(titlesA, {'Windows entry', 'Android entry', 'Windows follow-up'});
      expect(titlesB, titlesA);
      expect(mergedA.account.progress.revision, server.head.revision);
    },
  );

  test('restores the sync DEK from the current device cache', () async {
    final server = _MemoryRemoteSyncServer();
    final crypto = _testCrypto();
    final service = _service(server, crypto);
    final tokenKey = _key(6);
    final unlocked = await service.createAccount(
      baseUri: _baseUri,
      bootstrapToken: 'bootstrap-token',
      password: 'shared-master-password',
      displayName: 'Shared Vault',
      deviceName: 'Windows',
      tokenWrappingKey: tokenKey,
    );

    expect(unlocked.account.localKeyCache, isNotNull);
    final restored = await service.unlockCachedKeyMaterial(
      account: unlocked.account,
      tokenWrappingKey: tokenKey,
    );
    expect(restored, isNotNull);
    expect(restored!.syncDek, unlocked.keyMaterial.syncDek);
    expect(restored.hasSyncKek, isFalse);
    await expectLater(
      service.unlockCachedKeyMaterial(
        account: unlocked.account,
        tokenWrappingKey: _key(7),
      ),
      throwsA(isA<RemoteSyncCryptoException>()),
    );
  });

  test('rotates the key envelope without changing the sync DEK', () async {
    final server = _MemoryRemoteSyncServer();
    final crypto = _testCrypto();
    final service = _service(server, crypto);
    final tokenKey = _key(9);
    final unlocked = await service.createAccount(
      baseUri: _baseUri,
      bootstrapToken: 'bootstrap-token',
      password: 'old-master-password',
      displayName: 'Shared Vault',
      deviceName: 'Windows',
      tokenWrappingKey: tokenKey,
    );
    final pairing = await service.createPairingCode(unlocked.account);
    final pairedService = _service(
      server,
      RemoteSyncCryptoService(keyDeriver: _testKeyDeriver),
    );
    final tokenKeyB = _key(10);
    final paired = await pairedService.pairAccount(
      baseUri: _baseUri,
      pairingCode: pairing.code,
      password: 'old-master-password',
      deviceName: 'Android',
      tokenWrappingKey: tokenKeyB,
    );

    final rotated = await service.rotateKeyEnvelope(
      account: unlocked.account,
      keyMaterial: unlocked.keyMaterial,
      newPassword: 'new-master-password',
      tokenWrappingKey: tokenKey,
    );

    expect(rotated.account.keyEnvelope.envelopeRevision, 2);
    expect(rotated.account.keyEnvelope.keyGeneration, 1);
    expect(rotated.keyMaterial.syncDek, unlocked.keyMaterial.syncDek);
    expect(
      (await service.unlockCachedKeyMaterial(
        account: rotated.account,
        tokenWrappingKey: tokenKey,
      ))?.syncDek,
      unlocked.keyMaterial.syncDek,
    );
    final reopened = await service.unlockAccount(
      account: rotated.account,
      password: 'new-master-password',
    );
    expect(reopened.syncDek, unlocked.keyMaterial.syncDek);
    await expectLater(
      service.unlockAccount(
        account: rotated.account,
        password: 'old-master-password',
      ),
      throwsA(isA<RemoteSyncCryptoException>()),
    );
    final refreshed = await pairedService.refreshKeyEnvelope(
      account: paired.account,
      tokenWrappingKey: tokenKeyB,
    );
    expect(refreshed.keyEnvelope.envelopeRevision, 2);
    final pairedReopened = await pairedService.unlockAccount(
      account: refreshed,
      password: 'new-master-password',
    );
    expect(pairedReopened.syncDek, unlocked.keyMaterial.syncDek);
  });

  test('repairs the current device name without changing pairing', () async {
    final server = _MemoryRemoteSyncServer();
    final crypto = _testCrypto();
    final service = _service(server, crypto);
    final tokenKey = _key(11);
    final unlocked = await service.createAccount(
      baseUri: _baseUri,
      bootstrapToken: 'bootstrap-token',
      password: 'shared-master-password',
      displayName: 'Shared Vault',
      deviceName: 'Windows',
      tokenWrappingKey: tokenKey,
    );

    final updated = await service.updateCurrentDeviceName(
      account: unlocked.account,
      deviceName: 'Studio Workstation',
      tokenWrappingKey: tokenKey,
    );

    expect(updated.deviceId, unlocked.account.deviceId);
    expect(updated.deviceName, 'Studio Workstation');
    final devices = await service.listDevices(updated);
    expect(devices.single.name, 'Studio Workstation');
  });

  test('stops before upload when the active session becomes invalid', () async {
    final server = _MemoryRemoteSyncServer();
    final crypto = _testCrypto();
    final service = _service(server, crypto);
    final tokenKey = _key(8);
    final unlocked = await service.createAccount(
      baseUri: _baseUri,
      bootstrapToken: 'bootstrap-token',
      password: 'shared-master-password',
      displayName: 'Shared Vault',
      deviceName: 'Windows',
      tokenWrappingKey: tokenKey,
    );
    var vault = _vaultWithTitles(const ['Initial entry']);
    final initial = await service.synchronize(
      account: unlocked.account,
      keyMaterial: unlocked.keyMaterial,
      tokenWrappingKey: tokenKey,
      localVault: vault,
      saveLocal: (next) async {
        vault = next;
      },
    );
    final uploadsBefore = server.uploadCalls;
    vault = _withExtraItem(vault, 'Unsaved local edit');
    var guardCalls = 0;

    await expectLater(
      service.synchronize(
        account: initial.account,
        keyMaterial: unlocked.keyMaterial,
        tokenWrappingKey: tokenKey,
        localVault: vault,
        saveLocal: (next) async {
          vault = next;
        },
        ensureActive: () {
          guardCalls++;
          if (guardCalls >= 2) {
            throw StateError('session locked');
          }
        },
      ),
      throwsStateError,
    );
    expect(server.uploadCalls, uploadsBefore);
  });

  test('does not upload when saving the merged vault locally fails', () async {
    final server = _MemoryRemoteSyncServer();
    final crypto = _testCrypto();
    final service = _service(server, crypto);
    final tokenKey = _key(3);
    final unlocked = await service.createAccount(
      baseUri: _baseUri,
      bootstrapToken: 'bootstrap-token',
      password: 'shared-master-password',
      displayName: 'Shared Vault',
      deviceName: 'Windows',
      tokenWrappingKey: tokenKey,
    );
    var vault = _vaultWithTitles(const ['Local entry']);
    final initial = await service.synchronize(
      account: unlocked.account,
      keyMaterial: unlocked.keyMaterial,
      tokenWrappingKey: tokenKey,
      localVault: vault,
      saveLocal: (next) async {
        vault = next;
      },
    );
    final uploadsBefore = server.uploadCalls;
    vault = _withExtraItem(vault, 'Unsaved entry');
    final externalVault = _withExtraItem(
      _vaultWithTitles(const ['Local entry']),
      'Remote entry',
    );
    final externalBytes = await crypto.encryptVault(
      vaultData: externalVault,
      accountId: _MemoryRemoteSyncServer.accountId,
      revision: server.head.revision + 1,
      parentHash: server.head.hash,
      keyMaterial: unlocked.keyMaterial,
    );
    await server.installRevision(externalBytes);
    final remoteHeadBeforeAttempt = server.head;

    await expectLater(
      service.synchronize(
        account: initial.account,
        keyMaterial: unlocked.keyMaterial,
        tokenWrappingKey: tokenKey,
        localVault: vault,
        saveLocal: (_) async {
          throw StateError('local save failed');
        },
      ),
      throwsStateError,
    );

    expect(server.uploadCalls, uploadsBefore);
    expect(server.head.revision, remoteHeadBeforeAttempt.revision);
    expect(server.head.hash, remoteHeadBeforeAttempt.hash);
  });

  test('downloads and merges again after a revision conflict', () async {
    final server = _MemoryRemoteSyncServer();
    final crypto = _testCrypto();
    final service = _service(server, crypto);
    final tokenKey = _key(4);
    final unlocked = await service.createAccount(
      baseUri: _baseUri,
      bootstrapToken: 'bootstrap-token',
      password: 'shared-master-password',
      displayName: 'Shared Vault',
      deviceName: 'Windows',
      tokenWrappingKey: tokenKey,
    );
    var vault = _vaultWithTitles(const ['Initial entry']);
    final initial = await service.synchronize(
      account: unlocked.account,
      keyMaterial: unlocked.keyMaterial,
      tokenWrappingKey: tokenKey,
      localVault: vault,
      saveLocal: (next) async {
        vault = next;
      },
    );
    vault = _withExtraItem(vault, 'Local edit');

    server.beforeNextUpload = () async {
      server.beforeNextUpload = null;
      final winnerVault = _withExtraItem(
        _vaultWithTitles(const ['Initial entry']),
        'Competing edit',
      );
      final bytes = await crypto.encryptVault(
        vaultData: winnerVault,
        accountId: _MemoryRemoteSyncServer.accountId,
        revision: server.head.revision + 1,
        parentHash: server.head.hash,
        keyMaterial: unlocked.keyMaterial,
      );
      await server.installRevision(bytes);
    };

    final result = await service.synchronize(
      account: initial.account,
      keyMaterial: unlocked.keyMaterial,
      tokenWrappingKey: tokenKey,
      localVault: vault,
      saveLocal: (next) async {
        vault = next;
      },
    );

    expect(result.conflictRetries, 1);
    expect(result.uploaded, isTrue);
    expect(vault.activeItems.map((item) => item.title).toSet(), {
      'Initial entry',
      'Local edit',
      'Competing edit',
    });
  });

  test('rejects a rewritten server head without saving locally', () async {
    final server = _MemoryRemoteSyncServer();
    final crypto = _testCrypto();
    final service = _service(server, crypto);
    final tokenKey = _key(5);
    final unlocked = await service.createAccount(
      baseUri: _baseUri,
      bootstrapToken: 'bootstrap-token',
      password: 'shared-master-password',
      displayName: 'Shared Vault',
      deviceName: 'Windows',
      tokenWrappingKey: tokenKey,
    );
    final initial = await service.synchronize(
      account: unlocked.account,
      keyMaterial: unlocked.keyMaterial,
      tokenWrappingKey: tokenKey,
      localVault: _vaultWithTitles(const ['Stable entry']),
      saveLocal: (_) async {},
    );
    var saveCalls = 0;
    server.forceHead(
      RemoteSyncHead(
        revision: initial.account.progress.revision,
        hash: List.filled(64, 'f').join(),
      ),
    );

    await expectLater(
      service.synchronize(
        account: initial.account,
        keyMaterial: unlocked.keyMaterial,
        tokenWrappingKey: tokenKey,
        localVault: _vaultWithTitles(const ['Stable entry']),
        saveLocal: (_) async {
          saveCalls++;
        },
      ),
      throwsA(isA<RemoteSyncRollbackException>()),
    );
    expect(saveCalls, 0);
  });
}

final Uri _baseUri = Uri.parse('http://127.0.0.1:8787');

RemoteSyncCryptoService _testCrypto() =>
    RemoteSyncCryptoService(keyDeriver: _testKeyDeriver);

RemoteSyncService _service(
  _MemoryRemoteSyncServer server,
  RemoteSyncCryptoService crypto,
) => RemoteSyncService(
  stateStore: MemoryRemoteSyncStateStore(),
  cryptoService: crypto,
  apiFactory: (_) => server,
);

Future<Uint8List> _testKeyDeriver(String password, KdfConfig kdf) async {
  final hash = await Sha256().hash(
    utf8.encode(
      'cipherbook-remote-service-test:$password:'
      '${base64Encode(kdf.salt)}:${kdf.memoryKiB}:'
      '${kdf.iterations}:${kdf.parallelism}',
    ),
  );
  return Uint8List.fromList(hash.bytes);
}

Uint8List _key(int seed) =>
    Uint8List.fromList(List<int>.generate(32, (index) => index + seed));

VaultData _vaultWithTitles(List<String> titles) {
  final timestamp = DateTime(2026, 11, 16, 4, 0);
  return VaultData(
    items: [
      for (final title in titles)
        VaultItem(
          id: 'item-${title.toLowerCase().replaceAll(' ', '-')}',
          title: title,
          username: 'user@example.com',
          password: 'secret-$title',
          url: '',
          notes: '',
          tags: const [],
          createdAt: timestamp,
          updatedAt: timestamp,
        ),
    ],
    updatedAt: timestamp,
  );
}

VaultData _withExtraItem(VaultData vault, String title) {
  final timestamp = DateTime(2026, 11, 16, 4, vault.items.length + 1);
  return vault.copyWith(
    items: [
      ...vault.items,
      VaultItem(
        id: 'item-${title.toLowerCase().replaceAll(' ', '-')}',
        title: title,
        username: 'user@example.com',
        password: 'secret-$title',
        url: '',
        notes: '',
        tags: const [],
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
    ],
    updatedAt: timestamp,
  );
}

class _MemoryRemoteSyncServer implements RemoteSyncApi {
  static const String _pairingCode = 'ABCD-EFGH-JKLM-NPQR';
  static const String accountId = 'acct_memory_remote';
  static const String bootstrapTokenValue = 'bootstrap-token';

  final List<RemoteSyncDevice> _devices = [];
  final Map<int, Uint8List> _revisions = {};
  RemoteSyncKeyEnvelope? _envelope;
  Uint8List? _rotationVerifier;
  int _nextDevice = 1;
  RemoteSyncHead head = RemoteSyncHead.empty;
  Future<void> Function()? beforeNextUpload;
  int uploadCalls = 0;

  @override
  Future<RemoteSyncServerInfo> getServerInfo() async =>
      const RemoteSyncServerInfo(
        name: 'cipherbookd-memory',
        version: 'test',
        protocolVersion: remoteSyncProtocolVersion,
        maxBlobBytes: remoteSyncMaxDocumentBytes,
      );

  @override
  Future<RemoteSyncBootstrapResult> bootstrap({
    required String bootstrapToken,
    required String displayName,
    required String deviceName,
    required RemoteSyncKeyEnvelope keyEnvelope,
    required Uint8List rotationVerifier,
  }) async {
    if (bootstrapToken != bootstrapTokenValue) {
      throw const RemoteSyncHttpException(
        statusCode: 403,
        code: 'invalid_bootstrap_token',
        message: 'bootstrap authorization failed',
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
      id: 'pair_memory',
      code: _pairingCode,
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 10)),
    );
  }

  @override
  Future<RemoteSyncClaimResult> claimPairing({
    required String code,
    required String deviceName,
  }) async {
    if (code.replaceAll('-', '').toUpperCase() !=
        _pairingCode.replaceAll('-', '').toUpperCase()) {
      throw const RemoteSyncHttpException(
        statusCode: 422,
        code: 'invalid_pairing_code',
        message: 'pairing code is invalid',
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
  }

  @override
  Future<RemoteSyncHead> getHead(String deviceToken) async {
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
        message: 'revision was not found',
      );
    }
    final hash = await _hash(bytes);
    return RemoteSyncRevision(
      bytes: bytes,
      revision: revision,
      hash: hash,
      parentHash: revision == 1 ? '' : _parentHashes[revision]!,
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
    final hook = beforeNextUpload;
    if (hook != null) {
      await hook();
    }
    if (baseRevision != head.revision || parentHash != head.hash) {
      throw RemoteSyncConflictException(
        code: 'revision_conflict',
        message: 'vault head changed',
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

  Future<void> installRevision(Uint8List bytes) async {
    final revision = head.revision + 1;
    _revisions[revision] = Uint8List.fromList(bytes);
    _parentHashes[revision] = head.hash;
    head = RemoteSyncHead(
      revision: revision,
      hash: await _hash(bytes),
      updatedAt: DateTime.now().toUtc(),
    );
  }

  void forceHead(RemoteSyncHead value) {
    head = value;
  }

  final Map<int, String> _parentHashes = {};

  RemoteSyncDevice _newDevice(String name) {
    final now = DateTime(2026, 11, 16, 4, _nextDevice);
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
      if (_tokenFor(device.id) == token) {
        return device;
      }
    }
    throw const RemoteSyncHttpException(
      statusCode: 401,
      code: 'invalid_device_token',
      message: 'device authentication failed',
    );
  }

  String _tokenFor(String deviceId) =>
      'cbdev_${deviceId}_0123456789abcdef0123456789abcdef';

  Future<String> _hash(List<int> bytes) async {
    final hash = await Sha256().hash(bytes);
    return hash.bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }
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
