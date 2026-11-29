import 'dart:convert';
import 'dart:typed_data';

import '../models/remote_sync_models.dart';
import '../models/vault_models.dart';
import 'remote_sync_client.dart';
import 'remote_sync_crypto_service.dart';
import 'remote_sync_state_store.dart';

typedef RemoteSyncApiFactory = RemoteSyncApi Function(Uri baseUri);
typedef SaveRemoteMergedVault = Future<void> Function(VaultData mergedVault);
typedef RemoteSyncActivityGuard = void Function();

class RemoteSyncUnlockedAccount {
  const RemoteSyncUnlockedAccount({
    required this.account,
    required this.keyMaterial,
  });

  final RemoteSyncAccount account;
  final RemoteSyncKeyMaterial keyMaterial;
}

class RemoteSyncService {
  RemoteSyncService({
    required RemoteSyncStateStore stateStore,
    RemoteSyncCryptoService? cryptoService,
    RemoteSyncApiFactory? apiFactory,
  }) : _stateStore = stateStore,
       _cryptoService = cryptoService ?? RemoteSyncCryptoService(),
       _apiFactory =
           apiFactory ?? ((baseUri) => RemoteSyncClient(baseUri: baseUri));

  final RemoteSyncStateStore _stateStore;
  final RemoteSyncCryptoService _cryptoService;
  final RemoteSyncApiFactory _apiFactory;

  Future<RemoteSyncUnlockedAccount> createAccount({
    required Uri baseUri,
    required String bootstrapToken,
    required String password,
    required String displayName,
    required String deviceName,
    required Uint8List tokenWrappingKey,
  }) async {
    validateRemoteSyncBaseUri(baseUri);
    _requireText(bootstrapToken, '服务器初始化凭据');
    _requireText(password, '主密码');
    _requireText(displayName, '密码库名称');
    _requireText(deviceName, '设备名称');
    _validateTokenWrappingKey(tokenWrappingKey);
    final api = _apiFactory(baseUri);
    await api.getServerInfo();
    final bundle = await _cryptoService.createKeyEnvelope(password);
    final bootstrap = await api.bootstrap(
      bootstrapToken: bootstrapToken,
      displayName: displayName.trim(),
      deviceName: deviceName.trim(),
      keyEnvelope: bundle.envelope,
      rotationVerifier: bundle.rotationVerifier,
    );
    var account = RemoteSyncAccount(
      baseUri: baseUri,
      accountId: bootstrap.accountId,
      deviceId: bootstrap.device.id,
      deviceName: bootstrap.device.name,
      deviceToken: bootstrap.deviceToken,
      keyEnvelope: bundle.envelope,
    );
    await _stateStore.save(account, tokenWrappingKey);
    account = await cacheKeyMaterial(
      account: account,
      keyMaterial: bundle.keyMaterial,
      tokenWrappingKey: tokenWrappingKey,
    );
    return RemoteSyncUnlockedAccount(
      account: account,
      keyMaterial: bundle.keyMaterial,
    );
  }

  Future<RemoteSyncUnlockedAccount> pairAccount({
    required Uri baseUri,
    required String pairingCode,
    required String password,
    required String deviceName,
    required Uint8List tokenWrappingKey,
  }) async {
    validateRemoteSyncBaseUri(baseUri);
    _requireText(pairingCode, '配对码');
    _requireText(password, '主密码');
    _requireText(deviceName, '设备名称');
    _validateTokenWrappingKey(tokenWrappingKey);
    final api = _apiFactory(baseUri);
    await api.getServerInfo();
    final claim = await api.claimPairing(
      code: pairingCode,
      deviceName: deviceName.trim(),
    );
    final envelope = await api.getKeyEnvelope(claim.deviceToken);
    var account = RemoteSyncAccount(
      baseUri: baseUri,
      accountId: claim.accountId,
      deviceId: claim.device.id,
      deviceName: claim.device.name,
      deviceToken: claim.deviceToken,
      keyEnvelope: envelope,
    );
    await _stateStore.save(account, tokenWrappingKey);
    final keyMaterial = await _cryptoService.openKeyEnvelope(
      envelope: envelope,
      password: password,
    );
    account = await cacheKeyMaterial(
      account: account,
      keyMaterial: keyMaterial,
      tokenWrappingKey: tokenWrappingKey,
    );
    return RemoteSyncUnlockedAccount(
      account: account,
      keyMaterial: keyMaterial,
    );
  }

  Future<RemoteSyncAccount?> loadAccount(Uint8List tokenWrappingKey) =>
      _stateStore.load(tokenWrappingKey);

  Future<RemoteSyncAccount> saveAccount(
    RemoteSyncAccount account,
    Uint8List tokenWrappingKey,
  ) async {
    account.validate();
    _validateTokenWrappingKey(tokenWrappingKey);
    await _stateStore.save(account, tokenWrappingKey);
    return account;
  }

  Future<RemoteSyncKeyMaterial> unlockAccount({
    required RemoteSyncAccount account,
    required String password,
  }) => _cryptoService.openKeyEnvelope(
    envelope: account.keyEnvelope,
    password: password,
  );

  Future<RemoteSyncKeyMaterial?> unlockCachedKeyMaterial({
    required RemoteSyncAccount account,
    required Uint8List tokenWrappingKey,
  }) async {
    account.validate();
    _validateTokenWrappingKey(tokenWrappingKey);
    final cache = account.localKeyCache;
    if (cache == null) {
      return null;
    }
    return _cryptoService.unwrapSyncDekForDevice(
      baseUri: account.baseUri,
      accountId: account.accountId,
      deviceId: account.deviceId,
      cache: cache,
      tokenWrappingKey: tokenWrappingKey,
    );
  }

  Future<RemoteSyncAccount> cacheKeyMaterial({
    required RemoteSyncAccount account,
    required RemoteSyncKeyMaterial keyMaterial,
    required Uint8List tokenWrappingKey,
  }) async {
    account.validate();
    _validateTokenWrappingKey(tokenWrappingKey);
    if (keyMaterial.isCleared ||
        keyMaterial.keyGeneration != account.keyEnvelope.keyGeneration) {
      throw const RemoteSyncCryptoException('远程同步密钥与会话不匹配。');
    }
    final cache = await _cryptoService.wrapSyncDekForDevice(
      baseUri: account.baseUri,
      accountId: account.accountId,
      deviceId: account.deviceId,
      keyMaterial: keyMaterial,
      tokenWrappingKey: tokenWrappingKey,
    );
    final updated = account.copyWith(localKeyCache: cache);
    await _stateStore.save(updated, tokenWrappingKey);
    return updated;
  }

  Future<RemoteSyncServerInfo> getServerInfo(Uri baseUri) {
    validateRemoteSyncBaseUri(baseUri);
    return _apiFactory(baseUri).getServerInfo();
  }

  Future<RemoteSyncKeyEnvelope> getKeyEnvelope(RemoteSyncAccount account) =>
      _apiFactory(account.baseUri).getKeyEnvelope(account.deviceToken);

  Future<RemoteSyncAccount> refreshKeyEnvelope({
    required RemoteSyncAccount account,
    required Uint8List tokenWrappingKey,
  }) async {
    account.validate();
    _validateTokenWrappingKey(tokenWrappingKey);
    final latest = await getKeyEnvelope(account);
    if (latest.keyGeneration != account.keyEnvelope.keyGeneration) {
      throw const RemoteSyncRollbackException(
        '服务器改写了同步密钥 generation，已停止使用旧设备状态。',
      );
    }
    if (latest.envelopeRevision < account.keyEnvelope.envelopeRevision) {
      throw const RemoteSyncRollbackException('服务器同步密钥信封出现版本回退。');
    }
    if (latest.envelopeRevision == account.keyEnvelope.envelopeRevision) {
      if (!_sameKeyEnvelope(latest, account.keyEnvelope)) {
        throw const RemoteSyncRollbackException('服务器在相同信封版本上改写了同步密钥。');
      }
      return account;
    }
    final updated = account.copyWith(keyEnvelope: latest);
    await saveAccount(updated, tokenWrappingKey);
    return updated;
  }

  Future<RemoteSyncUnlockedAccount> rotateKeyEnvelope({
    required RemoteSyncAccount account,
    required RemoteSyncKeyMaterial keyMaterial,
    required String newPassword,
    required Uint8List tokenWrappingKey,
  }) async {
    account.validate();
    _validateTokenWrappingKey(tokenWrappingKey);
    if (keyMaterial.isCleared ||
        keyMaterial.keyGeneration != account.keyEnvelope.keyGeneration) {
      throw const RemoteSyncCryptoException('远程同步密钥与会话不匹配。');
    }
    final api = _apiFactory(account.baseUri);
    final expectedRevision = account.keyEnvelope.envelopeRevision;
    final verifier = await _cryptoService.rotationVerifierForKeyMaterial(
      keyMaterial,
    );
    final bundle = await _cryptoService.rewrapKeyEnvelope(
      keyMaterial: keyMaterial,
      newPassword: newPassword,
      envelopeRevision: expectedRevision + 1,
    );
    final serverEnvelope = await api.rotateKeyEnvelope(
      deviceToken: account.deviceToken,
      expectedEnvelopeRevision: expectedRevision,
      rotationVerifier: verifier,
      keyEnvelope: bundle.envelope,
    );
    if (!_sameKeyEnvelope(serverEnvelope, bundle.envelope)) {
      bundle.keyMaterial.clear();
      throw const RemoteSyncRollbackException('服务器返回了与请求不一致的同步密钥信封。');
    }
    var updated = account.copyWith(
      keyEnvelope: serverEnvelope,
      clearLocalKeyCache: true,
    );
    try {
      updated = await cacheKeyMaterial(
        account: updated,
        keyMaterial: bundle.keyMaterial,
        tokenWrappingKey: tokenWrappingKey,
      );
    } catch (_) {
      bundle.keyMaterial.clear();
      rethrow;
    }
    return RemoteSyncUnlockedAccount(
      account: updated,
      keyMaterial: bundle.keyMaterial,
    );
  }

  Future<RemoteSyncPairing> createPairingCode(RemoteSyncAccount account) =>
      _apiFactory(account.baseUri).createPairing(account.deviceToken);

  Future<RemoteSyncAccount> updateCurrentDeviceName({
    required RemoteSyncAccount account,
    required String deviceName,
    required Uint8List tokenWrappingKey,
  }) async {
    account.validate();
    _validateTokenWrappingKey(tokenWrappingKey);
    final normalized = deviceName.trim();
    _requireText(normalized, '设备名称');
    if (normalized.length > 128) {
      throw const RemoteSyncConfigurationException('设备名称不能超过 128 个字符。');
    }
    final device = await _apiFactory(account.baseUri).updateCurrentDeviceName(
      deviceToken: account.deviceToken,
      deviceName: normalized,
    );
    final updated = account.copyWith(deviceName: device.name);
    await saveAccount(updated, tokenWrappingKey);
    return updated;
  }

  Future<List<RemoteSyncDevice>> listDevices(RemoteSyncAccount account) =>
      _apiFactory(account.baseUri).listDevices(account.deviceToken);

  Future<void> revokeDevice({
    required RemoteSyncAccount account,
    required String deviceId,
  }) => _apiFactory(
    account.baseUri,
  ).revokeDevice(deviceToken: account.deviceToken, deviceId: deviceId);

  Future<RemoteSyncResult> synchronize({
    required RemoteSyncAccount account,
    required RemoteSyncKeyMaterial keyMaterial,
    required Uint8List tokenWrappingKey,
    required VaultData localVault,
    required SaveRemoteMergedVault saveLocal,
    RemoteSyncActivityGuard? ensureActive,
    int maxConflictRetries = 3,
  }) async {
    account.validate();
    localVault.validate();
    _validateTokenWrappingKey(tokenWrappingKey);
    if (keyMaterial.isCleared ||
        keyMaterial.keyGeneration != account.keyEnvelope.keyGeneration) {
      throw const RemoteSyncCryptoException('远程同步密钥与会话不匹配。');
    }
    if (maxConflictRetries < 0 || maxConflictRetries > 10) {
      throw const RemoteSyncConfigurationException('冲突重试次数超出范围。');
    }
    ensureActive?.call();

    final api = _apiFactory(account.baseUri);
    var workingVault = localVault;
    var downloaded = false;
    var localUpdated = false;
    var conflictRetries = 0;

    for (var attempt = 0; attempt <= maxConflictRetries; attempt++) {
      final head = await api.getHead(account.deviceToken);
      ensureActive?.call();
      _validateHeadAgainstProgress(head, account.progress);
      await _verifyKnownRevision(api: api, account: account, head: head);
      ensureActive?.call();

      VaultData? remoteVault;
      if (!head.isEmpty) {
        final revision = await api.downloadRevision(
          deviceToken: account.deviceToken,
          revision: head.revision,
        );
        ensureActive?.call();
        if (revision.hash != head.hash) {
          throw const RemoteSyncRollbackException(
            '远程 head 与 revision 内容哈希不一致。',
          );
        }
        remoteVault = await _cryptoService.decryptVault(
          bytes: revision.bytes,
          accountId: account.accountId,
          expectedRevision: head.revision,
          keyMaterial: keyMaterial,
        );
        ensureActive?.call();
        downloaded = true;

        final merged = workingVault.merge(remoteVault);
        if (!_sameVault(workingVault, merged)) {
          await saveLocal(merged);
          ensureActive?.call();
          localUpdated = true;
        }
        workingVault = merged;
      }

      final needsUpload = remoteVault == null
          ? !_isEmptyVault(workingVault)
          : !_sameVault(workingVault, remoteVault);
      if (!needsUpload) {
        final updatedAccount = await _saveProgress(
          account,
          head,
          tokenWrappingKey,
        );
        ensureActive?.call();
        return RemoteSyncResult(
          account: updatedAccount,
          downloaded: downloaded,
          localUpdated: localUpdated,
          uploaded: false,
          conflictRetries: conflictRetries,
        );
      }

      final nextRevision = head.revision + 1;
      ensureActive?.call();
      final documentBytes = await _cryptoService.encryptVault(
        vaultData: workingVault,
        accountId: account.accountId,
        revision: nextRevision,
        parentHash: head.hash,
        keyMaterial: keyMaterial,
      );
      ensureActive?.call();
      try {
        ensureActive?.call();
        final uploadedHead = await api.uploadRevision(
          deviceToken: account.deviceToken,
          revision: nextRevision,
          baseRevision: head.revision,
          parentHash: head.hash,
          bytes: documentBytes,
        );
        ensureActive?.call();
        _validateUploadedHead(uploadedHead, expectedRevision: nextRevision);
        final updatedAccount = await _saveProgress(
          account,
          uploadedHead,
          tokenWrappingKey,
        );
        ensureActive?.call();
        return RemoteSyncResult(
          account: updatedAccount,
          downloaded: downloaded,
          localUpdated: localUpdated,
          uploaded: true,
          conflictRetries: conflictRetries,
        );
      } on RemoteSyncConflictException {
        conflictRetries++;
        if (attempt >= maxConflictRetries) {
          rethrow;
        }
        // The next loop downloads the winner's head and merges it locally
        // before any new upload is attempted.
      }
    }
    throw const RemoteSyncRollbackException('远程同步冲突重试次数已耗尽。');
  }

  Future<void> _verifyKnownRevision({
    required RemoteSyncApi api,
    required RemoteSyncAccount account,
    required RemoteSyncHead head,
  }) async {
    final progress = account.progress;
    if (progress.revision == 0 || head.revision <= progress.revision) {
      return;
    }
    try {
      final known = await api.downloadRevision(
        deviceToken: account.deviceToken,
        revision: progress.revision,
      );
      if (known.hash != progress.hash) {
        throw const RemoteSyncRollbackException('服务器改写了已知 revision，已停止同步。');
      }
    } on RemoteSyncHttpException catch (error) {
      if (error.statusCode == 404) {
        throw const RemoteSyncRollbackException('服务器缺失已知 revision，已停止同步。');
      }
      rethrow;
    }
  }

  void _validateHeadAgainstProgress(
    RemoteSyncHead head,
    RemoteSyncProgress progress,
  ) {
    head.validate();
    progress.validate();
    if (head.revision < progress.revision) {
      throw const RemoteSyncRollbackException('服务器 head 出现 revision 回退。');
    }
    if (head.revision == progress.revision && head.hash != progress.hash) {
      throw const RemoteSyncRollbackException('服务器 head 在相同 revision 上被改写。');
    }
  }

  void _validateUploadedHead(
    RemoteSyncHead head, {
    required int expectedRevision,
  }) {
    head.validate();
    if (head.revision != expectedRevision) {
      throw const RemoteSyncException('服务器确认了错误的 revision。');
    }
  }

  Future<RemoteSyncAccount> _saveProgress(
    RemoteSyncAccount account,
    RemoteSyncHead head,
    Uint8List tokenWrappingKey,
  ) async {
    final updated = account.copyWith(
      progress: RemoteSyncProgress(
        revision: head.revision,
        hash: head.hash,
        lastSyncedAt: DateTime.now().toUtc(),
      ),
    );
    await _stateStore.save(updated, tokenWrappingKey);
    return updated;
  }

  void _requireText(String value, String fieldName) {
    if (value.trim().isEmpty) {
      throw RemoteSyncConfigurationException('$fieldName不能为空。');
    }
  }

  void _validateTokenWrappingKey(Uint8List key) {
    if (key.length != remoteSyncKeyMaterialLength) {
      throw const RemoteSyncConfigurationException('本地同步凭据密钥长度无效。');
    }
  }
}

bool _isEmptyVault(VaultData vault) =>
    vault.items.isEmpty && vault.categories.isEmpty;

bool _sameVault(VaultData left, VaultData right) =>
    _vaultFingerprint(left) == _vaultFingerprint(right);

String _vaultFingerprint(VaultData vault) {
  final items = vault.items.map((item) => jsonEncode(item.toJson())).toList()
    ..sort();
  final categories =
      vault.categories.map((category) => jsonEncode(category.toJson())).toList()
        ..sort();
  return '${items.join('|')}#${categories.join('|')}';
}

bool _sameKeyEnvelope(RemoteSyncKeyEnvelope left, RemoteSyncKeyEnvelope right) {
  left.validate();
  right.validate();
  return left.kdf.memoryKiB == right.kdf.memoryKiB &&
      left.kdf.iterations == right.kdf.iterations &&
      left.kdf.parallelism == right.kdf.parallelism &&
      _sameBytes(left.kdf.salt, right.kdf.salt) &&
      _sameBytes(left.wrappedSyncDek, right.wrappedSyncDek) &&
      left.keyGeneration == right.keyGeneration &&
      left.envelopeRevision == right.envelopeRevision;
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
