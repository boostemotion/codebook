import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:uuid/uuid.dart';

import '../models/bitwarden_bridge_models.dart';
import '../models/remote_sync_models.dart';
import '../models/vault_models.dart';
import '../models/vps_update_models.dart';
import '../services/bitwarden_interchange_service.dart';
import '../services/clipboard_service.dart';
import '../services/crypto_service.dart';
import '../services/device_key_store.dart';
import '../services/device_identity_service.dart';
import '../services/import_export_service.dart';
import '../services/lan_pairing_store.dart';
import '../services/lan_sync_service.dart';
import '../services/password_generator_service.dart';
import '../services/quick_unlock_preference_store.dart';
import '../services/remote_sync_crypto_service.dart';
import '../services/remote_sync_service.dart';
import '../services/totp_service.dart';
import '../services/vault_repository.dart';
import '../services/vps_release_service.dart';
import 'import_plan.dart';
import 'vault_controller_types.dart';

export 'import_plan.dart';
export 'vault_controller_types.dart';

AutoLockPreset? _presetForDuration(Duration duration) {
  for (final preset in AutoLockPreset.values) {
    if (preset.duration == duration) {
      return preset;
    }
  }
  return null;
}

class VaultController extends ChangeNotifier {
  VaultController({
    required VaultRepository repository,
    required CryptoService cryptoService,
    required ImportExportService importExportService,
    required DeviceKeyStore deviceKeyStore,
    required PasswordGeneratorService passwordGeneratorService,
    required ClipboardService clipboardService,
    BitwardenInterchangeService? bitwardenInterchangeService,
    LanSyncService? lanSyncService,
    LanPairingStore? pairingStore,
    QuickUnlockPreferenceStore? quickUnlockPreferenceStore,
    RemoteSyncService? remoteSyncService,
    VpsReleaseProvider? vpsReleaseProvider,
    Duration autoLockDuration = const Duration(minutes: 2),
  }) : _repository = repository,
       _cryptoService = cryptoService,
       _importExportService = importExportService,
       _deviceKeyStore = deviceKeyStore,
       _passwordGeneratorService = passwordGeneratorService,
       _clipboardService = clipboardService,
       _bitwardenInterchangeService =
           bitwardenInterchangeService ?? const BitwardenInterchangeService(),
       _pairingStore = pairingStore ?? LanPairingStore(),
       _lanSyncService =
           lanSyncService ?? LanSyncService(pairingStore: pairingStore),
       _quickUnlockPreferenceStore =
           quickUnlockPreferenceStore ?? MemoryQuickUnlockPreferenceStore(),
       _remoteSyncService = remoteSyncService,
       _vpsReleaseProvider = vpsReleaseProvider ?? VpsReleaseService(),
       _autoLockDuration = autoLockDuration,
       _autoLockPreset = _presetForDuration(autoLockDuration);

  final VaultRepository _repository;
  final CryptoService _cryptoService;
  final ImportExportService _importExportService;
  final DeviceKeyStore _deviceKeyStore;
  final PasswordGeneratorService _passwordGeneratorService;
  final ClipboardService _clipboardService;
  final BitwardenInterchangeService _bitwardenInterchangeService;
  final LanPairingStore _pairingStore;
  final LanSyncService _lanSyncService;
  final QuickUnlockPreferenceStore _quickUnlockPreferenceStore;
  final RemoteSyncService? _remoteSyncService;
  final VpsReleaseProvider _vpsReleaseProvider;
  Duration _autoLockDuration;
  AutoLockPreset? _autoLockPreset;
  final Uuid _uuid = const Uuid();

  bool _busy = false;
  bool _hasVault = false;
  VaultStorageState _storageState = VaultStorageState.loading;
  int _sessionGeneration = 0;
  int _externalUiDepth = 0;
  bool _disposed = false;
  bool _isUnlocked = false;
  bool _quickUnlockSupported = false;
  bool _quickUnlockEnabled = false;
  bool _allowQuickUnlockOnFirstLaunch = false;
  String _biometricCapability = 'none';
  bool _allowWeakBiometric = false;
  bool _masterPasswordVerifiedThisLaunch = false;
  String? _message;
  VaultData _vaultData = VaultData.empty();
  EncryptedVaultDocument? _document;
  Uint8List? _dataEncryptionKey;
  Uint8List? _sessionKek;
  Timer? _autoLockTimer;
  Timer? _lanAutoSyncTimer;
  Timer? _remoteAutoSyncTimer;
  bool _lanAutoSyncInFlight = false;
  bool _remoteSyncInFlight = false;
  bool _lanAutoHostSuppressed = false;
  Future<void> _mutationTail = Future<void>.value();
  LanSyncHost? _lanSyncHost;
  List<LanSyncPeer> _lanSyncPeers = const [];
  int _lanSyncCompletionRevision = 0;
  String? _lanSyncCompletionMessage;
  RemoteSyncAccount? _remoteSyncAccount;
  RemoteSyncKeyMaterial? _remoteSyncKeyMaterial;
  RemoteSyncResult? _remoteSyncLastResult;
  String? _remoteSyncError;
  int _remoteSyncCompletionRevision = 0;
  String? _remoteSyncCompletionMessage;
  VpsUpdateState _vpsUpdateState = VpsUpdateState.idle;
  bool _vpsUpdateCheckInFlight = false;

  bool get busy => _busy;
  bool get hasVault => _hasVault;
  VaultStorageState get storageState => _storageState;
  bool get canCreateVault => _storageState == VaultStorageState.absent;
  bool get canRecoverVault =>
      _storageState == VaultStorageState.recoveryAvailable;
  bool get externalUiActive => _externalUiDepth > 0;
  bool get isUnlocked => _isUnlocked;
  bool get quickUnlockSupported => _quickUnlockSupported;
  bool get quickUnlockEnabled => _quickUnlockEnabled;
  bool get allowQuickUnlockOnFirstLaunch => _allowQuickUnlockOnFirstLaunch;

  /// Platform biometric classification: `'strong'`, `'weak'`, or `'none'`.
  String get quickUnlockCapability => _biometricCapability;

  bool get weakBiometricQuickUnlockAllowed => _allowWeakBiometric;
  bool get canUseQuickUnlockNow =>
      _quickUnlockSupported &&
      _quickUnlockEnabled &&
      (_masterPasswordVerifiedThisLaunch || _allowQuickUnlockOnFirstLaunch);

  bool get masterPasswordVerifiedThisLaunch =>
      _masterPasswordVerifiedThisLaunch;

  bool get _quickUnlockIsIos => defaultTargetPlatform == TargetPlatform.iOS;

  String? get message => _message;
  VaultData get vaultData => _vaultData;
  AutoLockPreset? get autoLockPreset => _autoLockPreset;
  Duration get autoLockDuration => _autoLockDuration;
  LanSyncHost? get lanSyncHost => _lanSyncHost;
  List<LanSyncPeer> get lanSyncPeers => List.unmodifiable(_lanSyncPeers);
  int get lanSyncCompletionRevision => _lanSyncCompletionRevision;
  String? get lanSyncCompletionMessage => _lanSyncCompletionMessage;
  RemoteSyncAccount? get remoteSyncAccount => _remoteSyncAccount;
  RemoteSyncResult? get remoteSyncLastResult => _remoteSyncLastResult;
  String? get remoteSyncError => _remoteSyncError;
  int get remoteSyncCompletionRevision => _remoteSyncCompletionRevision;
  String? get remoteSyncCompletionMessage => _remoteSyncCompletionMessage;
  bool get remoteSyncConfigured => _remoteSyncAccount != null;
  bool get remoteSyncReady =>
      _remoteSyncAccount != null &&
      _remoteSyncKeyMaterial != null &&
      !_remoteSyncKeyMaterial!.isCleared;
  bool get remoteSyncAutoSyncEnabled =>
      _remoteSyncAccount?.autoSyncEnabled ?? false;
  VpsUpdateState get vpsUpdateState => _vpsUpdateState;

  void setAutoLockPreset(AutoLockPreset preset) {
    if (_autoLockPreset == preset && _autoLockDuration == preset.duration) {
      return;
    }
    _autoLockPreset = preset;
    _autoLockDuration = preset.duration;
    if (_isUnlocked) {
      _restartAutoLockTimer();
    }
    _notifyListeners();
  }

  Future<VaultOperationResult> bootstrap() {
    return _run(() async {
      final result = await _repository.inspect();
      _storageState = result.state;
      _document = result.state == VaultStorageState.available
          ? result.document
          : null;
      _hasVault = !result.canCreate;
      _biometricCapability = await _resolveBiometricCapability();
      _allowWeakBiometric = await _quickUnlockPreferenceStore
          .allowWeakBiometricQuickUnlock();
      if (_biometricCapability == 'weak') {
        // Align the native authenticator/key policy with the persisted
        // opt-in before probing the cache. A policy flip clears stale
        // keys/cache natively, so this also repairs half-configured state.
        await _setNativeWeakBiometricAllowed(_allowWeakBiometric);
      }
      _quickUnlockSupported =
          _biometricCapability == 'strong' ||
          (_biometricCapability == 'weak' && _allowWeakBiometric);
      _quickUnlockEnabled =
          _quickUnlockSupported && await _deviceKeyStore.hasWrappedDekCache();
      _allowQuickUnlockOnFirstLaunch =
          _quickUnlockSupported &&
          await _quickUnlockPreferenceStore.allowQuickUnlockOnFirstLaunch();
      _masterPasswordVerifiedThisLaunch = result.canCreate;
      if (!result.canCreate && result.state != VaultStorageState.available) {
        _message = result.error ?? '密码库需要恢复或修复，不能创建新密码库。';
      }
      if (!_runningFlutterTests) {
        unawaited(_discoverLanPeersSilently());
      }
    });
  }

  Future<VaultOperationResult> recoverVault() {
    return _runMutation(() async {
      if (!canRecoverVault) {
        throw StateError('当前没有可恢复的密码库副本。');
      }
      await _repository.recover();
      final result = await _repository.inspect();
      if (result.state != VaultStorageState.available ||
          result.document == null) {
        throw StateError('恢复后的密码库未通过验证。');
      }
      _storageState = result.state;
      _document = result.document;
      _hasVault = true;
      _message = '已从验证过的备份恢复密码库。';
    });
  }

  Future<VaultOperationResult> prepareDebugSession({int seedCount = 10}) {
    return _runMutation(() async {
      if (await _repository.exists()) {
        throw StateError('Debug seed skipped: existing vault detected.');
      }
      await _deviceKeyStore.clear();
      _quickUnlockEnabled = false;
      _quickUnlockSupported = false;

      const debugPassword = 'debug-only-password';
      final sessionGeneration = _sessionGeneration;
      final document = await _cryptoService.createVault(
        password: debugPassword,
      );
      _ensureSessionCurrent(sessionGeneration);
      await _repository.save(document);
      await _ensureSessionCurrentAfterWrite(sessionGeneration);
      _document = document;
      _hasVault = true;
      _storageState = VaultStorageState.available;
      await _unlockDocument(
        document,
        debugPassword,
        sessionGeneration: sessionGeneration,
      );

      final now = DateTime.now();
      final seededItems = List.generate(seedCount, (index) {
        final offset = seedCount - index;
        final timestamp = now.subtract(Duration(minutes: offset));
        return VaultItem(
          id: _uuid.v4(),
          title: 'Test Account ${index + 1}',
          username: 'user${1000 + index}@example.com',
          password: _passwordGeneratorService.generate(
            length: 14 + (index % 5),
            includeUppercase: true,
            includeDigits: true,
            includeSymbols: true,
          ),
          url: 'https://example${(index % 3) + 1}.com',
          notes: 'Debug seed item ${index + 1}',
          tags: ['debug', 'sample${(index % 3) + 1}'],
          createdAt: timestamp,
          updatedAt: timestamp,
          deletedAt: null,
        );
      });

      await _saveState(
        vaultData: VaultData(
          items: seededItems,
          updatedAt: now,
          categories: _vaultData.categories,
        ),
        keyEncryptionKey: _requireSessionKek(),
      );
      _ensureSessionCurrent(sessionGeneration);
      _masterPasswordVerifiedThisLaunch = true;
      _message = null;
    });
  }

  Future<VaultOperationResult> createVault(String password) {
    return _runMutation(() async {
      if (!canCreateVault) {
        throw StateError('现有密码库需要恢复、导出或重置，不能覆盖创建。');
      }
      _requirePassword(password, fieldName: '主密码');
      final sessionGeneration = _sessionGeneration;
      final document = await _cryptoService.createVault(password: password);
      _ensureSessionCurrent(sessionGeneration);
      await _repository.save(document);
      await _ensureSessionCurrentAfterWrite(sessionGeneration);
      _document = document;
      _hasVault = true;
      _storageState = VaultStorageState.available;
      await _unlockDocument(
        document,
        password,
        sessionGeneration: sessionGeneration,
      );
      _masterPasswordVerifiedThisLaunch = true;
      await _syncQuickUnlockCache();
      _ensureSessionCurrent(sessionGeneration);
      _message = '已创建新的加密密码库。';
    });
  }

  Future<VaultOperationResult> unlock(String password) {
    final sessionGeneration = _sessionGeneration;
    return _run(() async {
      _requirePassword(password, fieldName: '主密码');
      if (_storageState != VaultStorageState.available) {
        throw StateError('密码库需要恢复或修复后才能解锁。');
      }
      final document = _document ?? await _repository.load();
      if (document == null) {
        throw const VaultUnlockException('未找到本地密码库。');
      }
      await _unlockDocument(
        document,
        password,
        sessionGeneration: sessionGeneration,
      );
      _ensureSessionCurrent(sessionGeneration);
      _masterPasswordVerifiedThisLaunch = true;
      _message = '密码库已解锁。';
    });
  }

  Future<VaultOperationResult> unlockWithQuickUnlock() {
    final sessionGeneration = _sessionGeneration;
    return _run(() async {
      if (!_masterPasswordVerifiedThisLaunch &&
          !_allowQuickUnlockOnFirstLaunch) {
        throw StateError(
          '本次启动尚未验证主密码。请先输入一次主密码，'
          '或在工具页开启“冷启动直接快速解锁”。',
        );
      }
      if (!_quickUnlockSupported || !_quickUnlockEnabled) {
        throw StateError(
          _quickUnlockIsIos
              ? '面容识别快速解锁尚未开启或当前设备不支持，请使用主密码解锁后在工具页开启。'
              : '当前设备未开启快速解锁。',
        );
      }
      if (_storageState != VaultStorageState.available) {
        throw StateError('密码库需要恢复或修复后才能解锁。');
      }
      final document = _document ?? await _repository.load();
      if (document == null) {
        throw const VaultUnlockException('未找到本地密码库。');
      }
      final protectedKek = await _withExternalUi(
        _deviceKeyStore.readWrappedDek,
      );
      if (protectedKek == null) {
        throw StateError(
          _quickUnlockIsIos
              ? '面容识别快速解锁密钥不可用（可能认证被取消或面容录入已变更），请使用主密码解锁。'
              : '快速解锁密钥不可用。',
        );
      }
      final session = await _cryptoService.openVaultWithKek(
        document: document,
        keyEncryptionKey: protectedKek,
      );
      _ensureSessionCurrent(sessionGeneration);
      _document = document;
      _vaultData = session.vaultData;
      _dataEncryptionKey = session.dataEncryptionKey;
      _sessionKek = session.keyEncryptionKey;
      _isUnlocked = true;
      await _restoreRemoteSession();
      _restartAutoLockTimer();
      _scheduleLanAutoSync();
      _message = '已通过快速解锁打开密码库。';
    });
  }

  Future<ImportPlan?> previewImport(String importPassword) {
    final sessionGeneration = _sessionGeneration;
    final hadVaultAtPreview = _hasVault;
    return _runWithResult(() async {
      _requirePassword(importPassword, fieldName: '导入文件密码');
      final importPath = await _withExternalUi(
        _importExportService.pickImportPath,
      );
      _ensureSessionCurrent(sessionGeneration);
      if (importPath == null) {
        _message = '已取消导入。';
        return null;
      }
      final importBytes = await _importExportService.readFile(importPath);
      _ensureSessionCurrent(sessionGeneration);
      return _previewImportBytes(
        importBytes,
        importPassword,
        sessionGeneration: sessionGeneration,
        hadVaultAtPreview: hadVaultAtPreview,
      );
    });
  }

  Future<ImportPlan?> previewImportBytes(
    Uint8List importBytes,
    String importPassword,
  ) {
    final sessionGeneration = _sessionGeneration;
    return _runWithResult(() async {
      _requirePassword(importPassword, fieldName: '导入文件密码');
      return _previewImportBytes(
        importBytes,
        importPassword,
        sessionGeneration: sessionGeneration,
        hadVaultAtPreview: _hasVault,
      );
    });
  }

  Future<BitwardenImportPlan?> previewBitwardenImport() {
    final sessionGeneration = _sessionGeneration;
    return _runWithResult(() async {
      _ensureUnlocked();
      final importPath = await _withExternalUi(
        _importExportService.pickBitwardenImportPath,
      );
      _ensureSessionCurrent(sessionGeneration);
      if (importPath == null) {
        _message = '已取消 Bitwarden 导入。';
        return null;
      }
      final importBytes = await _importExportService.readFile(importPath);
      _ensureSessionCurrent(sessionGeneration);
      return _previewBitwardenImportBytes(
        importBytes,
        sessionGeneration: sessionGeneration,
      );
    });
  }

  Future<BitwardenImportPlan?> previewBitwardenImportBytes(
    Uint8List importBytes,
  ) {
    final sessionGeneration = _sessionGeneration;
    return _runWithResult(() async {
      _ensureUnlocked();
      return _previewBitwardenImportBytes(
        importBytes,
        sessionGeneration: sessionGeneration,
      );
    });
  }

  Future<BitwardenDeltaExportPlan?> previewBitwardenDeltaExport() {
    final sessionGeneration = _sessionGeneration;
    return _runWithResult(() async {
      _ensureUnlocked();
      final baselinePath = await _withExternalUi(
        _importExportService.pickBitwardenImportPath,
      );
      _ensureSessionCurrent(sessionGeneration);
      if (baselinePath == null) {
        _message = '已取消 Bitwarden 缺失项校验。';
        return null;
      }
      final baselineBytes = await _importExportService.readFile(baselinePath);
      _ensureSessionCurrent(sessionGeneration);
      return _previewBitwardenDeltaExportBytes(
        baselineBytes,
        sessionGeneration: sessionGeneration,
      );
    });
  }

  Future<BitwardenDeltaExportPlan?> previewBitwardenDeltaExportBytes(
    Uint8List baselineBytes,
  ) {
    final sessionGeneration = _sessionGeneration;
    return _runWithResult(() async {
      _ensureUnlocked();
      return _previewBitwardenDeltaExportBytes(
        baselineBytes,
        sessionGeneration: sessionGeneration,
      );
    });
  }

  Future<VaultOperationResult> applyBitwardenImport(
    BitwardenImportPlan plan, {
    Map<String, BitwardenImportAction> decisions = const {},
  }) {
    return _runMutation(() async {
      _ensureSessionCurrent(plan.sessionGeneration);
      _ensureUnlocked();
      final currentRevision = _document?.metadata?.revision ?? 0;
      if (currentRevision != plan.expectedRevision) {
        throw StateError('密码库在预览后发生了变化，请重新预览 Bitwarden 导入。');
      }

      final reviewById = <String, BitwardenImportReview>{
        for (final review in plan.reviews) review.importedItem.id: review,
      };
      final nextItems = List<VaultItem>.from(_vaultData.items);
      final usedIds = <String>{for (final item in nextItems) item.id};
      var importedCount = 0;
      var keptLocalCount = 0;
      for (final importedItem in plan.importedItems) {
        final action =
            decisions[importedItem.id] ?? BitwardenImportAction.keepBoth;
        final review = reviewById[importedItem.id];
        if (action == BitwardenImportAction.keepLocal) {
          keptLocalCount++;
          continue;
        }
        if (action == BitwardenImportAction.useImported) {
          if (review == null) {
            throw StateError('导入计划中的冲突条目已失效，请重新预览。');
          }
          if (review.hasAmbiguousMatches) {
            throw StateError('该导入项匹配到多个同强度本机账号，请保留两边并在密码库中人工核对。');
          }
          final localId = review.localItem.id;
          nextItems.removeWhere((item) => item.id == localId);
          usedIds.remove(localId);
          nextItems.add(
            importedItem.copyWith(
              id: localId,
              createdAt: review.localItem.createdAt,
              updatedAt: DateTime.now(),
              deletedAt: null,
            ),
          );
          usedIds.add(localId);
          importedCount++;
          continue;
        }

        var itemId = importedItem.id;
        if (usedIds.contains(itemId)) {
          itemId = _uuid.v4();
        }
        nextItems.add(
          importedItem.copyWith(
            id: itemId,
            updatedAt: DateTime.now(),
            deletedAt: null,
          ),
        );
        usedIds.add(itemId);
        importedCount++;
      }

      await _saveState(
        vaultData: _vaultData.copyWith(
          items: nextItems,
          updatedAt: DateTime.now(),
        ),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message =
          'Bitwarden 导入完成：写入 $importedCount 条'
          '${keptLocalCount == 0 ? '' : '，保留本机 $keptLocalCount 条'}。';
    });
  }

  Future<VaultOperationResult> exportBitwarden(BitwardenExchangeFormat format) {
    final sessionGeneration = _sessionGeneration;
    return _run(() async {
      _ensureUnlocked();
      _ensureSessionCurrent(sessionGeneration);
      final exportPath = await _withExternalUi(
        () => _importExportService.pickBitwardenExportPath(
          csv: format == BitwardenExchangeFormat.csv,
        ),
      );
      _ensureSessionCurrent(sessionGeneration);
      _ensureUnlocked();
      if (exportPath == null) {
        _message = '已取消 Bitwarden 导出。';
        return;
      }
      final bytes = format == BitwardenExchangeFormat.csv
          ? _bitwardenInterchangeService.encodeCsv(_vaultData.items)
          : _bitwardenInterchangeService.encodeJson(_vaultData.items);
      await _importExportService.writeFile(exportPath, bytes);
      _ensureSessionCurrent(sessionGeneration);
      _ensureUnlocked();
      _restartAutoLockTimer();
      _message =
          '已导出 ${format.name.toUpperCase()} 明文交换文件。'
          '请立即导入 Bitwarden，完成后删除该文件。';
    });
  }

  Future<VaultOperationResult> exportBitwardenDelta(
    BitwardenDeltaExportPlan plan,
    BitwardenExchangeFormat format,
  ) {
    return _run(() async {
      _ensureSessionCurrent(plan.sessionGeneration);
      _ensureUnlocked();
      if ((_document?.metadata?.revision ?? 0) != plan.expectedRevision) {
        throw StateError('密码库在预览后发生了变化，请重新校验 Bitwarden 缺失项。');
      }
      if (!plan.hasMissingItems) {
        _message = 'Bitwarden 中未发现需要补充的条目。';
        return;
      }
      final exportPath = await _withExternalUi(
        () => _importExportService.pickBitwardenExportPath(
          csv: format == BitwardenExchangeFormat.csv,
        ),
      );
      _ensureSessionCurrent(plan.sessionGeneration);
      _ensureUnlocked();
      if ((_document?.metadata?.revision ?? 0) != plan.expectedRevision) {
        throw StateError('密码库在预览后发生了变化，请重新校验 Bitwarden 缺失项。');
      }
      if (exportPath == null) {
        _message = '已取消 Bitwarden 缺失项导出。';
        return;
      }
      final bytes = format == BitwardenExchangeFormat.csv
          ? _bitwardenInterchangeService.encodeCsv(plan.missingItems)
          : _bitwardenInterchangeService.encodeJson(plan.missingItems);
      await _importExportService.writeFile(exportPath, bytes);
      _ensureSessionCurrent(plan.sessionGeneration);
      _ensureUnlocked();
      _restartAutoLockTimer();
      _message =
          '已导出 ${plan.missingItemCount} 条 Bitwarden 缺失项。'
          '请立即导入 Bitwarden，完成后删除该文件。';
    });
  }

  Future<Uint8List?> downloadLanSync({
    required LanSyncPeer peer,
    String? pairingCode,
    String? sharedPassword,
  }) {
    return _runWithResult(() async {
      final result = await _lanSyncService.downloadDetailed(
        peer: peer,
        pairingCode: pairingCode,
        accessToken: peer.accessToken,
        sharedPassword: sharedPassword,
      );
      final deviceId = result.deviceId ?? peer.deviceId;
      final accessToken = result.accessToken ?? peer.accessToken;
      if (deviceId != null && accessToken != null) {
        await _pairingStore.savePeer(
          LanPairingRecord(
            deviceId: deviceId,
            deviceName: peer.deviceName,
            address: peer.address,
            port: peer.port,
            vaultId: peer.vaultId,
            accessToken: accessToken,
            revision: result.revision ?? peer.revision,
            lastSeen: DateTime.now(),
          ),
        );
      }
      return result.bytes;
    });
  }

  Future<VaultOperationResult> startLanSyncShare({String? deviceName}) {
    return _run(() async {
      _ensureUnlocked();
      _lanAutoHostSuppressed = false;
      final rawBytes = await _repository.loadRaw();
      if (rawBytes == null) {
        throw StateError('本地密码库不存在。');
      }
      await _lanSyncHost?.close();
      _lanSyncHost = await _lanSyncService.startHost(
        documentBytes: rawBytes,
        deviceName: deviceName,
        authorizationKey: _requireSessionKek(),
        onMerge: _receiveLanMerge,
      );
      _message = '局域网分享已开启，配对码：${_lanSyncHost!.pairingCode}';
      _notifyListeners();
    });
  }

  Future<VaultOperationResult> stopLanSyncShare() {
    return _run(() async {
      _lanAutoHostSuppressed = true;
      await _lanSyncHost?.close();
      _lanSyncHost = null;
      _message = '已关闭局域网分享。';
      _notifyListeners();
    });
  }

  Future<VaultOperationResult> discoverLanSyncPeers() {
    return _run(() async {
      _lanSyncPeers = await _discoverPeers();
      _message = _lanSyncPeers.isEmpty ? '没有发现局域网分享设备。' : null;
      _notifyListeners();
    });
  }

  Future<List<LanSyncPeer>> _discoverPeers({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final peers = await _lanSyncService.discover(timeout: timeout);
    final identity = await _pairingStore.loadOrCreateIdentity();
    final records = await _pairingStore.loadPeers();
    return peers.where((peer) => peer.deviceId != identity.deviceId).map((
      peer,
    ) {
      final record = records.where((candidate) {
        return candidate.deviceId == peer.deviceId ||
            (candidate.address == peer.address &&
                candidate.vaultId == peer.vaultId);
      }).firstOrNull;
      return record == null
          ? peer
          : peer.copyWith(accessToken: record.accessToken);
    }).toList();
  }

  Future<VaultOperationResult> syncLanWithPassword(String password) {
    return _run(() async {
      _requirePassword(password, fieldName: '主密码');
      final generation = _sessionGeneration;
      if (_hasVault) {
        _ensureUnlocked();
        await _cryptoService.openVault(
          document: _document!,
          password: password,
        );
        _ensureSessionCurrent(generation);
        _lanAutoHostSuppressed = false;
        await _ensureLanAutoHost();
      }
      final peers = await _discoverPeers();
      _ensureSessionCurrent(generation);
      _lanSyncPeers = peers;
      if (peers.isEmpty) {
        throw StateError('未发现其他设备，请确认其他设备在同一局域网且密码本已解锁。');
      }
      final targets =
          <
            (
              LanSyncPeer,
              LanSyncDownloadResult,
              EncryptedVaultDocument,
              VaultSession,
            )
          >[];
      var failed = 0;
      for (final peer in peers) {
        try {
          final result = await _lanSyncService.downloadDetailed(
            peer: peer,
            sharedPassword: password,
          );
          _ensureSessionCurrent(generation);
          final document = EncryptedVaultDocument.decode(result.bytes);
          final session = await _cryptoService.openVault(
            document: document,
            password: password,
          );
          _ensureSessionCurrent(generation);
          targets.add((peer, result, document, session));
        } on Object {
          _ensureSessionCurrent(generation);
          failed++;
        }
      }
      if (targets.isEmpty) {
        throw StateError('没有设备通过主密码验证，请确认各端使用同一个主密码，并保持解锁。');
      }
      if (!_hasVault) {
        final plan = await _previewImportBytes(
          targets.first.$2.bytes,
          password,
          sessionGeneration: generation,
          hadVaultAtPreview: false,
        );
        final applied = await applyImportPlan(plan);
        if (!applied.succeeded) {
          throw StateError('无法建立本地密码库。');
        }
      }
      // Merge every verified snapshot before sending the union back to peers.
      // Network calls stay outside the mutation queue to avoid cross-device
      // deadlocks when two devices initiate sync at the same time.
      final mergeOperation = _mutationTail.then((_) async {
        _ensureSessionCurrent(generation);
        var union = _vaultData;
        for (final target in targets) {
          union = union.merge(target.$4.vaultData);
        }
        if (_vaultFingerprint(union) != _vaultFingerprint(_vaultData)) {
          await _saveState(
            vaultData: union,
            keyEncryptionKey: _requireSessionKek(),
          );
        }
      });
      _mutationTail = mergeOperation.then<void>((_) {}).catchError((_) {});
      await mergeOperation;
      var synced = 0;
      for (final (peer, result, document, session) in targets) {
        try {
          _ensureSessionCurrent(generation);
          final token = result.accessToken;
          if (token == null) {
            throw StateError('对端未返回同步授权。');
          }
          final outgoing = await _cryptoService.saveVaultWithKek(
            vaultData: _vaultData,
            keyEncryptionKey: session.keyEncryptionKey!,
            dataEncryptionKey: session.dataEncryptionKey,
            kdf: document.kdf,
            metadata: document.metadata,
          );
          _ensureSessionCurrent(generation);
          await _lanSyncService.uploadMerged(
            peer: peer,
            accessToken: token,
            documentBytes: outgoing.encode(),
          );
          _ensureSessionCurrent(generation);
          if (result.deviceId != null) {
            await _pairingStore.savePeer(
              LanPairingRecord(
                deviceId: result.deviceId!,
                deviceName: peer.deviceName,
                address: peer.address,
                port: peer.port,
                vaultId: peer.vaultId,
                accessToken: token,
                revision: document.metadata?.revision ?? 0,
                lastSeen: DateTime.now(),
              ),
            );
          }
          synced++;
        } on Object {
          _ensureSessionCurrent(generation);
          failed++;
        }
      }
      if (synced == 0) {
        throw StateError('已将对端数据合并到本机，但对端未确认接收；请更新所有设备后重试。');
      }
      final message =
          '同步成功：已与 $synced 台设备完成双向合并。'
          '${failed == 0 ? '' : '另有 $failed 台设备未完成，请检查版本、主密码和解锁状态后重试。'}';
      _markLanSyncCompletion(message);
    });
  }

  void _markLanSyncCompletion(String message) {
    _message = message;
    _lanSyncCompletionMessage = message;
    _lanSyncCompletionRevision++;
  }

  Future<VaultOperationResult> configureRemoteSync({
    required Uri baseUri,
    required String bootstrapToken,
    required String password,
    required String displayName,
    required String deviceName,
  }) {
    return _runOperation(() async {
      _ensureUnlocked();
      final remoteSyncService = _requireRemoteSyncService();
      final generation = _sessionGeneration;
      final tokenKey = _requireSessionKek();
      final unlocked = await remoteSyncService.createAccount(
        baseUri: baseUri,
        bootstrapToken: bootstrapToken,
        password: password,
        displayName: displayName,
        deviceName: deviceName,
        tokenWrappingKey: tokenKey,
      );
      _ensureSessionCurrent(generation);
      _adoptRemoteSession(unlocked);
      final result = await _syncRemoteNow(generation: generation);
      _message = result.uploaded ? 'VPS 同步已配置，当前密码库已上传。' : 'VPS 同步已配置。';
    }, setRemoteError: true);
  }

  Future<VaultOperationResult> pairRemoteSync({
    required Uri baseUri,
    required String pairingCode,
    required String password,
    required String deviceName,
  }) {
    return _runOperation(() async {
      _ensureUnlocked();
      final remoteSyncService = _requireRemoteSyncService();
      final generation = _sessionGeneration;
      final tokenKey = _requireSessionKek();
      late final RemoteSyncUnlockedAccount unlocked;
      try {
        unlocked = await remoteSyncService.pairAccount(
          baseUri: baseUri,
          pairingCode: pairingCode,
          password: password,
          deviceName: deviceName,
          tokenWrappingKey: tokenKey,
        );
      } catch (_) {
        final claimedAccount = await remoteSyncService.loadAccount(tokenKey);
        if (claimedAccount != null) {
          _clearRemoteKeyMaterial();
          _remoteSyncAccount = claimedAccount;
        }
        rethrow;
      }
      _ensureSessionCurrent(generation);
      _adoptRemoteSession(unlocked);
      final result = await _syncRemoteNow(generation: generation);
      _message = result.localUpdated
          ? 'VPS 配对成功，远程密码库已合并到本机。'
          : 'VPS 配对成功，当前密码库已是最新。';
    }, setRemoteError: true);
  }

  Future<VaultOperationResult> unlockRemoteSync(String password) {
    return _runOperation(() async {
      _ensureUnlocked();
      final remoteSyncService = _requireRemoteSyncService();
      var account = _remoteSyncAccount;
      if (account == null) {
        throw StateError('尚未配置 VPS 远程同步。');
      }
      final generation = _sessionGeneration;
      final tokenKey = _requireSessionKek();
      account = await remoteSyncService.refreshKeyEnvelope(
        account: account,
        tokenWrappingKey: tokenKey,
      );
      _ensureSessionCurrent(generation);
      _remoteSyncAccount = account;
      final keyMaterial = await remoteSyncService.unlockAccount(
        account: account,
        password: password,
      );
      _ensureSessionCurrent(generation);
      final updated = await remoteSyncService.cacheKeyMaterial(
        account: account,
        keyMaterial: keyMaterial,
        tokenWrappingKey: tokenKey,
      );
      _ensureSessionCurrent(generation);
      _replaceRemoteKeyMaterial(keyMaterial);
      _remoteSyncAccount = updated;
      _remoteSyncError = null;
      _scheduleRemoteAutoSync();
      _message = 'VPS 同步密钥已解锁。';
    }, setRemoteError: true);
  }

  Future<VaultOperationResult> syncRemote() {
    return _runOperation(() async {
      _ensureUnlocked();
      final generation = _sessionGeneration;
      final result = await _syncRemoteNow(generation: generation);
      _message = _remoteSyncMessage(result);
    }, setRemoteError: true);
  }

  Future<VpsUpdateState> checkVpsUpdate() async {
    if (_vpsUpdateCheckInFlight) {
      return _vpsUpdateState;
    }
    final account = _requireRemoteAccount();
    final generation = _sessionGeneration;
    _vpsUpdateCheckInFlight = true;
    _vpsUpdateState = VpsUpdateState(
      phase: VpsUpdatePhase.checking,
      serverVersion: _vpsUpdateState.serverVersion,
      latestVersion: _vpsUpdateState.latestVersion,
      releaseUrl: _vpsUpdateState.releaseUrl,
    );
    _notifyListeners();

    String? serverVersion;
    VpsReleaseInfo? latestRelease;
    try {
      final serverInfo = await _requireRemoteSyncService().getServerInfo(
        account.baseUri,
      );
      serverVersion = serverInfo.version;
      latestRelease = await _vpsReleaseProvider.latestStableRelease();
      _ensureSessionCurrent(generation);
      if (latestRelease == null) {
        throw const VpsReleaseException('GitHub 中还没有可用的 VPS Release。');
      }
      final comparison = compareSemanticVersions(
        latestRelease.version,
        serverInfo.version,
      );
      if (comparison == null) {
        throw VpsReleaseException(
          '无法比较服务端版本 ${serverInfo.version} 与 ${latestRelease.version}。',
        );
      }
      _vpsUpdateState = VpsUpdateState(
        phase: comparison > 0
            ? VpsUpdatePhase.updateAvailable
            : VpsUpdatePhase.upToDate,
        serverVersion: serverInfo.version,
        latestVersion: latestRelease.version,
        releaseUrl: latestRelease.pageUrl,
        checkedAt: DateTime.now().toUtc(),
      );
    } on Object catch (error) {
      if (!_disposed && generation == _sessionGeneration) {
        _vpsUpdateState = VpsUpdateState(
          phase: VpsUpdatePhase.failed,
          serverVersion: serverVersion ?? _vpsUpdateState.serverVersion,
          latestVersion:
              latestRelease?.version ?? _vpsUpdateState.latestVersion,
          releaseUrl: latestRelease?.pageUrl ?? _vpsUpdateState.releaseUrl,
          error: error.toString(),
          checkedAt: DateTime.now().toUtc(),
        );
      }
    } finally {
      _vpsUpdateCheckInFlight = false;
      _notifyListeners();
    }
    return _vpsUpdateState;
  }

  Future<VaultOperationResult> setRemoteSyncAutoSyncEnabled(bool enabled) {
    return _runOperation(() async {
      _ensureUnlocked();
      final remoteSyncService = _requireRemoteSyncService();
      final account = _remoteSyncAccount;
      if (account == null) {
        throw StateError('尚未配置 VPS 远程同步。');
      }
      final generation = _sessionGeneration;
      final updated = await remoteSyncService.saveAccount(
        account.copyWith(autoSyncEnabled: enabled),
        _requireSessionKek(),
      );
      _ensureSessionCurrent(generation);
      _remoteSyncAccount = updated;
      if (enabled) {
        _scheduleRemoteAutoSync();
        unawaited(_runRemoteAutoSync());
      } else {
        _remoteAutoSyncTimer?.cancel();
        _remoteAutoSyncTimer = null;
      }
      _message = enabled ? '已开启 VPS 自动同步。' : '已关闭 VPS 自动同步。';
    }, setRemoteError: true);
  }

  Future<RemoteSyncPairing?> createRemotePairingCode() {
    return _runWithResult(() async {
      _ensureUnlocked();
      final remoteSyncService = _requireRemoteSyncService();
      final account = _requireRemoteAccount();
      return remoteSyncService.createPairingCode(account);
    });
  }

  Future<List<RemoteSyncDevice>?> listRemoteDevices() {
    return _runWithResult(() async {
      _ensureUnlocked();
      final remoteSyncService = _requireRemoteSyncService();
      final account = _requireRemoteAccount();
      final devices = await remoteSyncService.listDevices(account);
      return devices
          .map(
            (device) => device.id == account.deviceId
                ? device.copyWith(name: account.deviceName)
                : device,
          )
          .toList(growable: false);
    });
  }

  Future<void> refreshRemoteDeviceName(String deviceName) async {
    if (!_isUnlocked) {
      return;
    }
    final normalized = normalizeDeviceName(deviceName);
    final account = _remoteSyncAccount;
    final remoteSyncService = _remoteSyncService;
    final tokenKey = _sessionKek;
    if (normalized == null ||
        account == null ||
        remoteSyncService == null ||
        tokenKey == null) {
      return;
    }
    try {
      final updated = await remoteSyncService.updateCurrentDeviceName(
        account: account,
        deviceName: normalized,
        tokenWrappingKey: tokenKey,
      );
      if (!_disposed && _isUnlocked) {
        _remoteSyncAccount = updated;
        _notifyListeners();
      }
    } on Object {
      // Older servers do not expose the rename endpoint. Keep the local
      // identity current so the next compatible request can repair it.
      try {
        final updated = account.copyWith(deviceName: normalized);
        await remoteSyncService.saveAccount(updated, tokenKey);
        if (!_disposed && _isUnlocked) {
          _remoteSyncAccount = updated;
          _notifyListeners();
        }
      } on Object {
        // Device naming is opportunistic and must not block synchronization.
      }
    }
  }

  /// Removes a paired remote device. The caller must supply the current
  /// vault master password; it is verified against the unlocked session
  /// KEK (via the same KDF derivation used at unlock) before any remote
  /// revocation request is made. Wrong password or cancel (handled by
  /// the UI never calling this) leaves device state untouched. The
  /// password is never logged or persisted.
  Future<VaultOperationResult> revokeRemoteDevice({
    required String deviceId,
    required String password,
  }) {
    return _runOperation(() async {
      _ensureUnlocked();
      final remoteSyncService = _requireRemoteSyncService();
      final account = _requireRemoteAccount();
      final generation = _sessionGeneration;
      await _verifyCurrentMasterPassword(password);
      _ensureSessionCurrent(generation);
      await remoteSyncService.revokeDevice(
        account: account,
        deviceId: deviceId,
      );
      _message = '已移除配对设备。';
    }, setRemoteError: true);
  }

  Future<void> _verifyCurrentMasterPassword(String password) async {
    _requirePassword(password, fieldName: '主密码');
    final document = _document;
    if (document == null) {
      throw StateError('本地密码库不存在。');
    }
    final sessionKek = _requireSessionKek();
    final derived = await _cryptoService.deriveKekBytes(password, document.kdf);
    try {
      if (!_constantTimeBytesEqual(derived, sessionKek)) {
        throw StateError('主密码不正确，无法移除设备。');
      }
    } finally {
      derived.fillRange(0, derived.length, 0);
    }
  }

  static bool _constantTimeBytesEqual(Uint8List a, Uint8List b) {
    var diff = a.length ^ b.length;
    final length = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < length; i++) {
      final av = i < a.length ? a[i] : 0;
      final bv = i < b.length ? b[i] : 0;
      diff |= av ^ bv;
    }
    return diff == 0;
  }

  Future<void> _receiveLanMerge(Uint8List bytes) async {
    final generation = _sessionGeneration;
    final operation = _mutationTail.then((_) async {
      _ensureSessionCurrent(generation);
      _ensureUnlocked();
      final document = EncryptedVaultDocument.decode(bytes);
      if (document.metadata?.vaultId != _document?.metadata?.vaultId) {
        throw StateError('同步目标密码库不匹配。');
      }
      final session = await _cryptoService.openVaultWithKek(
        document: document,
        keyEncryptionKey: _requireSessionKek(),
      );
      _ensureSessionCurrent(generation);
      final merged = _vaultData.merge(session.vaultData);
      final hasChanges =
          _vaultFingerprint(merged) != _vaultFingerprint(_vaultData);
      if (hasChanges) {
        await _saveState(
          vaultData: merged,
          keyEncryptionKey: _requireSessionKek(),
        );
      }
      _markLanSyncCompletion(
        hasChanges ? '同步成功：已接收并合并其他设备的密码本更新。' : '同步成功：其他设备已完成同步，当前密码本已是最新。',
      );
      _notifyListeners();
    });
    _mutationTail = operation.then<void>((_) {}).catchError((_) {});
    await operation;
  }

  Future<void> _discoverLanPeersSilently() async {
    try {
      final peers = await _discoverPeers(timeout: const Duration(seconds: 1));
      if (_disposed) {
        return;
      }
      _lanSyncPeers = peers;
      _notifyListeners();
    } on Object {
      // Discovery is opportunistic and must never block opening the vault.
    }
  }

  Future<VaultOperationResult> applyImportPlan(ImportPlan plan) {
    return _runMutation(() async {
      _ensureSessionCurrent(plan.sessionGeneration);
      if (_hasVault != plan.hadVaultAtPreview) {
        throw StateError('本地密码库状态已变化，请重新预览导入。');
      }
      final sessionGeneration = _sessionGeneration;
      if (!_hasVault) {
        await _repository.importRaw(plan.rawBytes);
        await _ensureSessionCurrentAfterWrite(sessionGeneration);
        _document = plan.importedDocument;
        _hasVault = true;
        _storageState = VaultStorageState.available;
        _vaultData = plan.importedSession.vaultData;
        _dataEncryptionKey = plan.importedSession.dataEncryptionKey;
        _sessionKek = plan.importedSession.keyEncryptionKey;
        _isUnlocked = true;
        await _restoreRemoteSession();
        _restartAutoLockTimer();
        _scheduleLanAutoSync();
        await _syncQuickUnlockCache();
        _ensureSessionCurrent(sessionGeneration);
        _masterPasswordVerifiedThisLaunch = true;
        _message = '已导入为本地密码库。';
        return;
      }

      _ensureUnlocked();
      final merged = _vaultData.merge(plan.importedSession.vaultData);
      await _saveState(
        vaultData: merged,
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = '导入完成，已按更新时间合并。';
    });
  }

  Future<VaultOperationResult> importIntoCurrentVault(
    String importPassword,
  ) async {
    final plan = await previewImport(importPassword);
    if (plan == null) {
      return const VaultOperationResult();
    }
    return applyImportPlan(plan);
  }

  Future<VaultOperationResult> exportVault({String? exportPassword}) {
    final sessionGeneration = _sessionGeneration;
    return _run(() async {
      _ensureSessionCurrent(sessionGeneration);
      _ensureUnlocked();
      final exportPath = await _withExternalUi(
        _importExportService.pickExportPath,
      );
      _ensureSessionCurrent(sessionGeneration);
      _ensureUnlocked();
      if (exportPath == null) {
        _message = '已取消导出。';
        return;
      }

      Uint8List bytesToWrite;
      if (exportPassword != null && exportPassword.trim().isNotEmpty) {
        _requirePassword(exportPassword, fieldName: '导出密码');
        _ensureSessionCurrent(sessionGeneration);
        _ensureUnlocked();
        final exported = await _cryptoService.createPasswordProtectedExport(
          vaultData: _vaultData,
          password: exportPassword,
        );
        _ensureSessionCurrent(sessionGeneration);
        _ensureUnlocked();
        bytesToWrite = exported.encode();
      } else {
        final raw = await _repository.loadRaw();
        _ensureSessionCurrent(sessionGeneration);
        _ensureUnlocked();
        if (raw == null) {
          throw StateError('本地密码库不存在。');
        }
        bytesToWrite = raw;
      }

      _ensureSessionCurrent(sessionGeneration);
      _ensureUnlocked();
      await _importExportService.writeFile(exportPath, bytesToWrite);
      _ensureSessionCurrent(sessionGeneration);
      _ensureUnlocked();
      _restartAutoLockTimer();
      _message = exportPassword == null || exportPassword.trim().isEmpty
          ? '已导出加密备份。'
          : '已使用独立导出密码导出加密备份。';
    });
  }

  Future<VaultOperationResult> addOrUpdateItem({
    String? id,
    required String title,
    required String username,
    required String password,
    required String url,
    required String notes,
    required List<String> tags,
    String? totpSecret,
    String? categoryId,
  }) {
    return _runMutation(() async {
      _ensureUnlocked();
      if (title.trim().isEmpty) {
        throw ArgumentError('名称不能为空。');
      }
      final normalizedTotpSecret = totpSecret?.trim();
      if (normalizedTotpSecret?.isNotEmpty ?? false) {
        await const TotpService().generate(normalizedTotpSecret!);
      }
      final now = DateTime.now();
      final existing = id == null
          ? null
          : _vaultData.items.where((item) => item.id == id).firstOrNull;
      if (existing?.isDeleted ?? false) {
        throw StateError('请先从回收站恢复条目。');
      }
      final item = VaultItem(
        id: existing?.id ?? _uuid.v4(),
        title: title.trim(),
        username: username.trim(),
        password: password,
        url: url.trim(),
        notes: notes.trim(),
        tags: tags,
        totpSecret: (normalizedTotpSecret?.isEmpty ?? true)
            ? null
            : normalizedTotpSecret,
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
        deletedAt: null,
        kind: existing?.kind ?? VaultItemKind.login,
        folder: categoryId ?? existing?.folder ?? '',
        favorite: existing?.favorite ?? false,
      );
      item.validate();
      await _saveState(
        vaultData: _vaultData.upsert(item),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = existing == null ? '条目已新增。' : '条目已更新。';
    });
  }

  Future<VaultOperationResult> addCategory(String name) {
    return _runMutation(() async {
      _ensureUnlocked();
      final normalized = name.trim();
      if (normalized.isEmpty) {
        throw ArgumentError('分类名称不能为空。');
      }
      if (_vaultData.categoryByName(normalized) != null) {
        throw StateError('已存在同名分类。');
      }
      if (_vaultData.categories.length >= maxVaultCategories) {
        throw StateError('分类数量已达上限。');
      }
      final now = DateTime.now();
      final category = VaultCategory(
        id: _uuid.v4(),
        name: normalized,
        createdAt: now,
        updatedAt: now,
        sortIndex: _vaultData.categories.length,
      );
      category.validate();
      await _saveState(
        vaultData: _vaultData.copyWith(
          categories: [..._vaultData.categories, category],
        ),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = '分类已新增。';
    });
  }

  Future<VaultOperationResult> renameCategory({
    required String categoryId,
    required String name,
  }) {
    return _runMutation(() async {
      _ensureUnlocked();
      final normalized = name.trim();
      if (normalized.isEmpty) {
        throw ArgumentError('分类名称不能为空。');
      }
      final category = _vaultData.categoryById(categoryId);
      if (category == null) {
        throw StateError('未找到要重命名的分类。');
      }
      final duplicate = _vaultData.categoryByName(normalized);
      if (duplicate != null && duplicate.id != category.id) {
        throw StateError('已存在同名分类。');
      }
      final nextCategory = category.copyWith(
        name: normalized,
        updatedAt: DateTime.now(),
      );
      nextCategory.validate();
      await _saveState(
        vaultData: _vaultData.copyWith(
          categories: [
            for (final current in _vaultData.categories)
              if (current.id == category.id) nextCategory else current,
          ],
        ),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = '分类已重命名。';
    });
  }

  Future<VaultOperationResult> deleteCategory(String categoryId) {
    return _runMutation(() async {
      _ensureUnlocked();
      final category = _vaultData.categoryById(categoryId);
      if (category == null) {
        throw StateError('未找到要删除的分类。');
      }
      final now = DateTime.now();
      final nextItems = _vaultData.items.map((item) {
        if (item.isDeleted || item.folder != category.id) {
          return item;
        }
        return item.copyWith(folder: '', updatedAt: now);
      }).toList();
      await _saveState(
        vaultData: VaultData(
          items: nextItems,
          categories: _vaultData.categories
              .where((current) => current.id != category.id)
              .toList(),
          updatedAt: now,
        ),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = '分类已删除，密码已移回全部密码。';
    });
  }

  Future<VaultOperationResult> reorderCategories(List<String> categoryIds) {
    return _runMutation(() async {
      _ensureUnlocked();
      final currentIds = _vaultData.categories.map((category) => category.id);
      if (categoryIds.length != _vaultData.categories.length ||
          !currentIds.toSet().containsAll(categoryIds) ||
          categoryIds.toSet().length != categoryIds.length) {
        throw StateError('分类顺序无效。');
      }
      final ordered = [
        for (final categoryId in categoryIds)
          _vaultData.categories.firstWhere(
            (category) => category.id == categoryId,
          ),
      ];
      final orderedWithIndexes = [
        for (var index = 0; index < ordered.length; index++)
          ordered[index].sortIndex == index
              ? ordered[index]
              : ordered[index].copyWith(
                  sortIndex: index,
                  updatedAt: DateTime.now(),
                ),
      ];
      final changed = [
        for (var index = 0; index < ordered.length; index++)
          ordered[index].id != _vaultData.categories[index].id,
      ].any((changedItem) => changedItem);
      if (!changed) {
        return;
      }
      await _saveState(
        vaultData: _vaultData.copyWith(categories: orderedWithIndexes),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = '分类顺序已更新。';
    });
  }

  Future<VaultOperationResult> assignItemToCategory({
    required String itemId,
    String? categoryId,
  }) {
    return _runMutation(() async {
      _ensureUnlocked();
      final item = _vaultData.items
          .where((item) => item.id == itemId)
          .firstOrNull;
      if (item == null || item.isDeleted) {
        throw StateError('未找到可移动的条目。');
      }
      if (categoryId != null && categoryId.isNotEmpty) {
        if (_vaultData.categoryById(categoryId) == null) {
          throw StateError('目标分类不存在。');
        }
      }
      if (item.folder == (categoryId ?? '')) {
        _message = '密码已在该分类中。';
        return;
      }
      final now = DateTime.now();
      await _saveState(
        vaultData: _vaultData.withCategoryAssigned(
          itemId: itemId,
          categoryId: categoryId,
          updatedAt: now,
        ),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = categoryId == null || categoryId.isEmpty
          ? '密码已移出分类。'
          : '密码已移动到分类。';
    });
  }

  Future<VaultOperationResult> setItemFavorite({
    required String itemId,
    required bool favorite,
  }) {
    return _runMutation(() async {
      _ensureUnlocked();
      final item = _vaultData.items
          .where((item) => item.id == itemId)
          .firstOrNull;
      if (item == null || item.isDeleted) {
        throw StateError('未找到可收藏的条目。');
      }
      if (item.favorite == favorite) {
        _message = favorite ? '该条目已收藏。' : '该条目未收藏。';
        return;
      }
      final updatedItem = item.copyWith(
        favorite: favorite,
        updatedAt: DateTime.now(),
      );
      updatedItem.validate();
      await _saveState(
        vaultData: _vaultData.upsert(updatedItem),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = favorite ? '已收藏。' : '已取消收藏。';
    });
  }

  Future<VaultOperationResult> deleteItem(String id) {
    return _runMutation(() async {
      _ensureUnlocked();
      final item = _vaultData.items.where((item) => item.id == id).firstOrNull;
      if (item == null || item.isDeleted) {
        throw StateError('未找到可删除的条目。');
      }
      final now = DateTime.now();
      await _saveState(
        vaultData: _vaultData.markDeleted(id, now),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = '条目已移至回收站。';
    });
  }

  Future<VaultOperationResult> restoreItem(String id) {
    return _runMutation(() async {
      _ensureUnlocked();
      final item = _vaultData.items.where((item) => item.id == id).firstOrNull;
      if (item == null || !item.isDeleted) {
        throw StateError('未找到可恢复的条目。');
      }
      final now = DateTime.now();
      await _saveState(
        vaultData: _vaultData.restoreItem(id, now),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = '条目已恢复。';
    });
  }

  Future<VaultOperationResult> deleteItemPermanently(String id) {
    return _runMutation(() async {
      _ensureUnlocked();
      final item = _vaultData.items.where((item) => item.id == id).firstOrNull;
      if (item == null || !item.isDeleted) {
        throw StateError('未找到可永久删除的条目。');
      }
      await _saveState(
        vaultData: _vaultData.removePermanently(id, DateTime.now()),
        keyEncryptionKey: _requireSessionKek(),
      );
      _message = '条目已永久删除。';
    });
  }

  Future<VaultOperationResult> changeMasterPassword({
    required String oldPassword,
    required String newPassword,
  }) {
    return _runMutation(() async {
      _requirePassword(oldPassword, fieldName: '当前主密码');
      _requirePassword(newPassword, fieldName: '新主密码');
      _ensureUnlocked();
      final sessionGeneration = _sessionGeneration;
      final document = _document;
      if (document == null) {
        throw StateError('本地密码库不存在。');
      }
      final rewrapped = await _cryptoService.rewrapMasterPassword(
        document: document,
        oldPassword: oldPassword,
        newPassword: newPassword,
      );
      _ensureSessionCurrent(sessionGeneration);
      await _repository.save(rewrapped);
      await _ensureSessionCurrentAfterWrite(sessionGeneration);
      final session = await _cryptoService.openVault(
        document: rewrapped,
        password: newPassword,
      );
      _ensureSessionCurrent(sessionGeneration);
      _document = rewrapped;
      _lanSyncHost?.updateDocument(rewrapped.encode());
      _dataEncryptionKey = session.dataEncryptionKey;
      _sessionKek = session.keyEncryptionKey;
      _lanSyncHost?.updateAuthorizationKey(_sessionKek!);
      _vaultData = session.vaultData;
      _isUnlocked = true;
      var remoteRotated = false;
      final remoteService = _remoteSyncService;
      final remoteAccount = _remoteSyncAccount;
      final clearRemoteCacheError =
          remoteService == null || remoteAccount == null;
      if (remoteService != null && remoteAccount != null) {
        var remoteKeyMaterial = _remoteSyncKeyMaterial;
        if (remoteKeyMaterial == null || remoteKeyMaterial.isCleared) {
          try {
            remoteKeyMaterial = await remoteService.unlockAccount(
              account: remoteAccount,
              password: oldPassword,
            );
            _ensureSessionCurrent(sessionGeneration);
            _replaceRemoteKeyMaterial(remoteKeyMaterial);
          } on Object catch (error) {
            _remoteSyncError = '本地主密码已更新，但 VPS 同步密钥未能打开：$error';
            remoteKeyMaterial = null;
          }
        }
        if (remoteKeyMaterial != null && !remoteKeyMaterial.isCleared) {
          remoteRotated = await _rotateRemoteEnvelopeForPasswordChange(
            remoteAccount: remoteAccount,
            keyMaterial: remoteKeyMaterial,
            newPassword: newPassword,
            tokenKey: _sessionKek!,
            generation: sessionGeneration,
          );
          if (remoteRotated) {
            _remoteSyncError = null;
          }
        }
      }
      await _rewrapRemoteKeyCacheForCurrentSession(
        clearError: clearRemoteCacheError || remoteRotated,
      );
      await _syncQuickUnlockCache();
      _ensureSessionCurrent(sessionGeneration);
      _restartAutoLockTimer();
      _message = '主密码已更新。';
    });
  }

  Future<VaultOperationResult> enableQuickUnlock() {
    return _runMutation(() async {
      _ensureUnlocked();
      if (!_quickUnlockSupported) {
        throw StateError(
          _quickUnlockIsIos
              ? '当前设备不支持面容识别快速解锁（可能未在系统设置中录入面容），无法开启。主密码解锁不受影响。'
              : _biometricCapability == 'weak'
              ? '当前设备仅支持弱级人脸识别，请先开启“允许弱级人脸快速解锁（安全性较低）”。'
              : '当前设备不支持快速解锁。',
        );
      }
      await _syncQuickUnlockCache(forceEnable: true);
      _message = '已在当前设备开启快速解锁。';
    });
  }

  Future<VaultOperationResult> disableQuickUnlock() {
    return _runMutation(() async {
      if (_allowQuickUnlockOnFirstLaunch) {
        await _quickUnlockPreferenceStore.setAllowQuickUnlockOnFirstLaunch(
          false,
        );
        _allowQuickUnlockOnFirstLaunch = false;
      }
      await _deviceKeyStore.clear();
      _quickUnlockEnabled = false;
      _message = '已关闭当前设备的快速解锁。';
    });
  }

  Future<VaultOperationResult> setAllowQuickUnlockOnFirstLaunch(bool value) {
    return _runMutation(() async {
      _ensureUnlocked();
      if (!_quickUnlockSupported || !_quickUnlockEnabled) {
        throw StateError(_quickUnlockIsIos ? '请先开启面容识别快速解锁。' : '请先开启快速解锁。');
      }
      await _quickUnlockPreferenceStore.setAllowQuickUnlockOnFirstLaunch(value);
      _allowQuickUnlockOnFirstLaunch = value;
      _message = value ? '冷启动时可以直接使用系统认证解锁。' : '冷启动后首次解锁需要输入主密码。';
    });
  }

  Future<String> _resolveBiometricCapability() async {
    final store = _deviceKeyStore;
    if (store is WeakBiometricCapableDeviceKeyStore) {
      return store.biometricCapability();
    }
    return (await store.isSupported()) ? 'strong' : 'none';
  }

  Future<void> _setNativeWeakBiometricAllowed(bool allowed) async {
    final store = _deviceKeyStore;
    if (store is WeakBiometricCapableDeviceKeyStore) {
      await store.setWeakBiometricAllowed(allowed);
    }
  }

  /// Android weak-biometric opt-in. Enabling only aligns the native
  /// policy; the user still explicitly enables quick unlock afterwards
  /// (which stores a fresh wrapped DEK under the weak policy). Disabling
  /// resets quick unlock to a clean not-enabled state.
  Future<VaultOperationResult> setAllowWeakBiometricQuickUnlock(bool value) {
    return _runMutation(() async {
      _ensureUnlocked();
      if (value && _biometricCapability != 'weak') {
        throw StateError('当前设备没有可用的弱级生物识别。');
      }
      await _quickUnlockPreferenceStore.setAllowWeakBiometricQuickUnlock(value);
      await _setNativeWeakBiometricAllowed(value);
      _allowWeakBiometric = value;
      _quickUnlockSupported =
          _biometricCapability == 'strong' ||
          (_biometricCapability == 'weak' && value);
      // A policy flip replaces keys/cache natively; reflect that here so
      // the UI never claims quick unlock is on with a stale cache.
      _quickUnlockEnabled = false;
      if (_allowQuickUnlockOnFirstLaunch) {
        await _quickUnlockPreferenceStore.setAllowQuickUnlockOnFirstLaunch(
          false,
        );
        _allowQuickUnlockOnFirstLaunch = false;
      }
      _message = value ? '已允许弱级人脸快速解锁（安全性较低），请开启快速解锁完成设置。' : '已关闭弱级人脸快速解锁。';
    });
  }

  String generatePassword({
    int length = 20,
    bool includeUppercase = true,
    bool includeDigits = true,
    bool includeSymbols = true,
  }) {
    return _passwordGeneratorService.generate(
      length: length,
      includeUppercase: includeUppercase,
      includeDigits: includeDigits,
      includeSymbols: includeSymbols,
    );
  }

  Future<VaultOperationResult> copySecret(String text) {
    return _run(() async {
      _ensureUnlocked();
      if (text.isEmpty) {
        throw ArgumentError('没有可复制的内容。');
      }
      await _clipboardService.copyText(text);
      _restartAutoLockTimer();
      _message = '已复制到剪贴板，30 秒后自动清空。';
    });
  }

  void registerActivity() {
    if (_isUnlocked) {
      _restartAutoLockTimer();
    }
  }

  Future<void> handleAppLifecycle(AppLifecycleState state) async {
    final shouldLock =
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached;
    if (_isUnlocked && shouldLock) {
      await lock();
    }
  }

  Future<void> handleAppPaused() =>
      handleAppLifecycle(AppLifecycleState.paused);

  Future<void> lock() async {
    // Clear session state synchronously, before any await. Previously the
    // LAN host was closed first and the state was cleared afterwards: a
    // quick unlock right after resuming the app (while the close was
    // still in flight) produced a fresh session that the tail of this
    // lock then wiped, leaving the user back at the lock screen despite
    // a successful unlock — a timing-dependent resume race.
    _sessionGeneration++;
    _autoLockTimer?.cancel();
    _lanAutoSyncTimer?.cancel();
    _lanAutoSyncTimer = null;
    _lanAutoSyncInFlight = false;
    _lanAutoHostSuppressed = false;
    final host = _lanSyncHost;
    _lanSyncHost = null;
    _isUnlocked = false;
    _vaultData = VaultData.empty();
    _dataEncryptionKey = null;
    _sessionKek = null;
    _clearRemoteSession();
    _message = '密码库已锁定。';
    _notifyListeners();
    await host?.close();
    await _clipboardService.clearIfOwned();
    _notifyListeners();
  }

  void clearMessage() {
    if (_message == null) {
      return;
    }
    _message = null;
    _notifyListeners();
  }

  Future<void> _unlockDocument(
    EncryptedVaultDocument document,
    String password, {
    int? sessionGeneration,
  }) async {
    final session = await _cryptoService.openVault(
      document: document,
      password: password,
    );
    if (sessionGeneration != null) {
      _ensureSessionCurrent(sessionGeneration);
    }
    _document = document;
    _vaultData = session.vaultData;
    _dataEncryptionKey = session.dataEncryptionKey;
    _sessionKek = session.keyEncryptionKey;
    _isUnlocked = true;
    await _restoreRemoteSession();
    _restartAutoLockTimer();
    _scheduleLanAutoSync();
  }

  Future<ImportPlan> _previewImportBytes(
    Uint8List importBytes,
    String importPassword, {
    required int sessionGeneration,
    required bool hadVaultAtPreview,
  }) async {
    _ensureSessionCurrent(sessionGeneration);
    final importedDocument = EncryptedVaultDocument.decode(importBytes);
    _ensureSessionCurrent(sessionGeneration);
    final importedSession = await _cryptoService.openVault(
      document: importedDocument,
      password: importPassword,
    );
    _ensureSessionCurrent(sessionGeneration);
    return ImportPlan(
      sessionGeneration: sessionGeneration,
      hadVaultAtPreview: hadVaultAtPreview,
      rawBytes: importBytes,
      importedDocument: importedDocument,
      importedSession: importedSession,
      summary: _buildImportSummary(importedSession.vaultData),
    );
  }

  BitwardenImportPlan _previewBitwardenImportBytes(
    Uint8List importBytes, {
    required int sessionGeneration,
  }) {
    _ensureSessionCurrent(sessionGeneration);
    _ensureUnlocked();
    final parsed = _bitwardenInterchangeService.decode(importBytes);
    _ensureSessionCurrent(sessionGeneration);
    return _bitwardenInterchangeService.createImportPlan(
      importedItems: parsed.items,
      localVault: _vaultData,
      sessionGeneration: sessionGeneration,
      expectedRevision: _document?.metadata?.revision ?? 0,
      unsupportedItems: parsed.unsupportedItems,
      warnings: parsed.warnings,
    );
  }

  BitwardenDeltaExportPlan _previewBitwardenDeltaExportBytes(
    Uint8List baselineBytes, {
    required int sessionGeneration,
  }) {
    _ensureSessionCurrent(sessionGeneration);
    _ensureUnlocked();
    final parsed = _bitwardenInterchangeService.decode(baselineBytes);
    _ensureSessionCurrent(sessionGeneration);
    return _bitwardenInterchangeService.createDeltaExportPlan(
      localVault: _vaultData,
      bitwardenItems: parsed.items,
      sessionGeneration: sessionGeneration,
      expectedRevision: _document?.metadata?.revision ?? 0,
      unsupportedItems: parsed.unsupportedItems,
      warnings: parsed.warnings,
    );
  }

  Future<void> _restoreRemoteSession() async {
    final remoteSyncService = _remoteSyncService;
    if (remoteSyncService == null) {
      return;
    }
    final tokenKey = _sessionKek;
    if (tokenKey == null || _disposed) {
      return;
    }
    try {
      final account = await remoteSyncService.loadAccount(tokenKey);
      if (_disposed || !_isUnlocked || _sessionKek == null) {
        return;
      }
      _clearRemoteKeyMaterial();
      _remoteSyncAccount = account;
      _remoteSyncError = null;
      _vpsUpdateState = VpsUpdateState.idle;
      if (account == null) {
        _remoteAutoSyncTimer?.cancel();
        _remoteAutoSyncTimer = null;
        return;
      }
      try {
        final cached = await remoteSyncService.unlockCachedKeyMaterial(
          account: account,
          tokenWrappingKey: tokenKey,
        );
        if (_disposed || !_isUnlocked || _sessionKek == null) {
          cached?.clear();
          return;
        }
        if (cached != null) {
          _replaceRemoteKeyMaterial(cached);
        }
      } on Object catch (error) {
        _remoteSyncError = '本机 VPS 同步密钥缓存不可用：$error';
      }
      _scheduleRemoteAutoSync();
      _notifyListeners();
    } on Object catch (error) {
      _clearRemoteSession();
      _remoteSyncError = '无法读取本机 VPS 同步状态：$error';
      _notifyListeners();
    }
  }

  void _adoptRemoteSession(RemoteSyncUnlockedAccount unlocked) {
    _replaceRemoteKeyMaterial(unlocked.keyMaterial);
    _remoteSyncAccount = unlocked.account;
    _remoteSyncLastResult = null;
    _remoteSyncError = null;
    _vpsUpdateState = VpsUpdateState.idle;
    _scheduleRemoteAutoSync();
  }

  void _replaceRemoteKeyMaterial(RemoteSyncKeyMaterial next) {
    final previous = _remoteSyncKeyMaterial;
    if (previous != null && !identical(previous, next)) {
      previous.clear();
    }
    _remoteSyncKeyMaterial = next;
  }

  void _clearRemoteKeyMaterial() {
    _remoteSyncKeyMaterial?.clear();
    _remoteSyncKeyMaterial = null;
    _remoteAutoSyncTimer?.cancel();
    _remoteAutoSyncTimer = null;
    _remoteSyncInFlight = false;
  }

  void _clearRemoteSession() {
    _clearRemoteKeyMaterial();
    _remoteSyncAccount = null;
    _remoteSyncLastResult = null;
    _vpsUpdateState = VpsUpdateState.idle;
  }

  RemoteSyncAccount _requireRemoteAccount() {
    final account = _remoteSyncAccount;
    if (account == null) {
      throw StateError('尚未配置 VPS 远程同步。');
    }
    return account;
  }

  RemoteSyncService _requireRemoteSyncService() {
    final service = _remoteSyncService;
    if (service == null) {
      throw StateError('当前构建未启用 VPS 远程同步。');
    }
    return service;
  }

  Future<RemoteSyncResult> _syncRemoteNow({required int generation}) async {
    final remoteSyncService = _requireRemoteSyncService();
    final account = _requireRemoteAccount();
    final keyMaterial = _remoteSyncKeyMaterial;
    if (keyMaterial == null || keyMaterial.isCleared) {
      throw StateError('VPS 同步密钥尚未解锁，请先验证主密码。');
    }
    final tokenKey = _requireSessionKek();
    final result = await remoteSyncService.synchronize(
      account: account,
      keyMaterial: keyMaterial,
      tokenWrappingKey: tokenKey,
      localVault: _vaultData,
      saveLocal: (mergedVault) =>
          _saveState(vaultData: mergedVault, keyEncryptionKey: tokenKey),
      ensureActive: () => _ensureSessionCurrent(generation),
    );
    _ensureSessionCurrent(generation);
    _remoteSyncAccount = result.account;
    _remoteSyncLastResult = result;
    _remoteSyncError = null;
    final message = _remoteSyncMessage(result);
    if (result.localUpdated || result.uploaded) {
      _remoteSyncCompletionMessage = message;
      _remoteSyncCompletionRevision++;
    }
    _scheduleRemoteAutoSync();
    return result;
  }

  String _remoteSyncMessage(RemoteSyncResult result) {
    if (result.localUpdated && result.uploaded) {
      return 'VPS 同步成功：已合并其他设备的更新并上传最新版本。';
    }
    if (result.localUpdated) {
      return 'VPS 同步成功：已合并其他设备的更新。';
    }
    if (result.uploaded) {
      return 'VPS 同步成功：本机更新已上传。';
    }
    return 'VPS 同步成功：所有设备已是最新版本。';
  }

  void _scheduleRemoteAutoSync() {
    if (_runningFlutterTests) {
      return;
    }
    _remoteAutoSyncTimer?.cancel();
    final account = _remoteSyncAccount;
    final keyMaterial = _remoteSyncKeyMaterial;
    if (_disposed ||
        !_isUnlocked ||
        account == null ||
        !account.autoSyncEnabled ||
        keyMaterial == null ||
        keyMaterial.isCleared) {
      _remoteAutoSyncTimer = null;
      return;
    }
    _remoteAutoSyncTimer = Timer.periodic(
      const Duration(minutes: 5),
      (_) => unawaited(_runRemoteAutoSync()),
    );
  }

  Future<void> _runRemoteAutoSync() async {
    if (_disposed || !_isUnlocked || _remoteSyncInFlight) {
      return;
    }
    final account = _remoteSyncAccount;
    final keyMaterial = _remoteSyncKeyMaterial;
    if (account == null ||
        !account.autoSyncEnabled ||
        keyMaterial == null ||
        keyMaterial.isCleared) {
      return;
    }
    _remoteSyncInFlight = true;
    final operation = _mutationTail.then((_) async {
      if (_disposed || !_isUnlocked) {
        return;
      }
      final generation = _sessionGeneration;
      try {
        final result = await _syncRemoteNow(generation: generation);
        _message = _remoteSyncMessage(result);
        _notifyListeners();
      } on Object catch (error) {
        if (!_disposed && generation == _sessionGeneration) {
          _remoteSyncError = error.toString();
          _notifyListeners();
        }
      }
    });
    _mutationTail = operation.then<void>((_) {});
    try {
      await operation;
    } finally {
      _remoteSyncInFlight = false;
    }
  }

  Future<bool> _rotateRemoteEnvelopeForPasswordChange({
    required RemoteSyncAccount remoteAccount,
    required RemoteSyncKeyMaterial keyMaterial,
    required String newPassword,
    required Uint8List tokenKey,
    required int generation,
  }) async {
    try {
      final rotated = await _requireRemoteSyncService().rotateKeyEnvelope(
        account: remoteAccount,
        keyMaterial: keyMaterial,
        newPassword: newPassword,
        tokenWrappingKey: tokenKey,
      );
      _ensureSessionCurrent(generation);
      _replaceRemoteKeyMaterial(rotated.keyMaterial);
      _remoteSyncAccount = rotated.account;
      _remoteSyncLastResult = null;
      _remoteSyncError = null;
      _scheduleRemoteAutoSync();
      return true;
    } on Object catch (error) {
      if (!_disposed && generation == _sessionGeneration) {
        _remoteSyncError = '本地主密码已更新，但 VPS 密钥信封轮换失败：$error';
      }
      return false;
    }
  }

  Future<void> _rewrapRemoteKeyCacheForCurrentSession({
    bool clearError = true,
  }) async {
    final remoteSyncService = _remoteSyncService;
    if (remoteSyncService == null) {
      return;
    }
    final account = _remoteSyncAccount;
    final keyMaterial = _remoteSyncKeyMaterial;
    final tokenKey = _sessionKek;
    if (account == null || tokenKey == null) {
      return;
    }
    try {
      final updated = keyMaterial != null && !keyMaterial.isCleared
          ? await remoteSyncService.cacheKeyMaterial(
              account: account,
              keyMaterial: keyMaterial,
              tokenWrappingKey: tokenKey,
            )
          : await remoteSyncService.saveAccount(
              account.copyWith(clearLocalKeyCache: true),
              tokenKey,
            );
      if (!_disposed && _isUnlocked) {
        _remoteSyncAccount = updated;
        if (updated.localKeyCache == null) {
          _clearRemoteKeyMaterial();
          _remoteSyncError = '本机主密码已更新，请重新输入 VPS 同步密钥对应的主密码。';
        } else if (clearError) {
          _remoteSyncError = null;
        }
        _scheduleRemoteAutoSync();
      }
    } on Object catch (error) {
      if (!_disposed && _isUnlocked) {
        _remoteSyncError = '无法更新本机 VPS 同步密钥缓存：$error';
      }
    }
  }

  Future<void> _saveState({
    required VaultData vaultData,
    required Uint8List keyEncryptionKey,
    int? revisionFloor,
  }) async {
    final sessionGeneration = _sessionGeneration;
    final currentDocument = _document;
    final dataEncryptionKey = _dataEncryptionKey;
    if (currentDocument == null || dataEncryptionKey == null) {
      throw StateError('密码库会话已锁定。');
    }
    final currentMetadata = currentDocument.metadata;
    final nextRevision = currentMetadata == null
        ? 0
        : currentMetadata.revision + 1;
    final metadata = currentMetadata == null
        ? VaultMetadata(vaultId: _uuid.v4(), keyGeneration: 1, revision: 0)
        : VaultMetadata(
            vaultId: currentMetadata.vaultId,
            keyGeneration: currentMetadata.keyGeneration,
            revision: revisionFloor == null || nextRevision >= revisionFloor
                ? nextRevision
                : revisionFloor,
          );
    final updatedAt = DateTime.now();
    final document = await _cryptoService.saveVaultWithKek(
      vaultData: vaultData.copyWith(updatedAt: updatedAt),
      keyEncryptionKey: keyEncryptionKey,
      dataEncryptionKey: dataEncryptionKey,
      kdf: currentDocument.kdf,
      metadata: metadata,
    );
    _ensureSessionCurrent(sessionGeneration);
    await _repository.save(document);
    await _ensureSessionCurrentAfterWrite(sessionGeneration);
    _document = document;
    _lanSyncHost?.updateDocument(document.encode());
    _vaultData = vaultData.copyWith(updatedAt: updatedAt);
    _sessionKek = keyEncryptionKey;
    _lanSyncHost?.updateAuthorizationKey(keyEncryptionKey);
    _ensureSessionCurrent(sessionGeneration);
    _restartAutoLockTimer();
  }

  String _vaultFingerprint(VaultData data) {
    final items = data.items.map((item) => jsonEncode(item.toJson())).toList()
      ..sort();
    final categories = data.categories
        .map(
          (category) => '${category.id}:${category.name}:${category.sortIndex}',
        )
        .toList();
    return '${items.join('|')}#${categories.join('|')}';
  }

  void _ensureSessionCurrent(int expectedGeneration) {
    if (_disposed || expectedGeneration != _sessionGeneration) {
      throw StateError('密码库会话已锁定或已失效。');
    }
  }

  Future<void> _ensureSessionCurrentAfterWrite(int expectedGeneration) async {
    try {
      _ensureSessionCurrent(expectedGeneration);
    } on StateError {
      final result = await _repository.inspect();
      _storageState = result.state;
      _document = result.state == VaultStorageState.available
          ? result.document
          : null;
      _hasVault = !result.canCreate;
      rethrow;
    }
  }

  void _ensureUnlocked() {
    if (!_isUnlocked || _dataEncryptionKey == null) {
      throw StateError('密码库已锁定。');
    }
  }

  Uint8List _requireSessionKek() {
    if (_sessionKek == null) {
      throw StateError('此操作需要快速解锁或已通过密码认证的会话。');
    }
    return _sessionKek!;
  }

  void _requirePassword(String value, {required String fieldName}) {
    if (value.trim().isEmpty) {
      throw ArgumentError('$fieldName不能为空。');
    }
  }

  Future<void> _syncQuickUnlockCache({bool forceEnable = false}) async {
    if (!_quickUnlockSupported || _sessionKek == null) {
      return;
    }
    if (_quickUnlockEnabled || forceEnable) {
      // Storing requires a biometric prompt on Android: mark it as
      // external UI so the lifecycle guard does not lock the vault (and
      // pop routes) while the system prompt owns focus.
      await _withExternalUi(
        () => _deviceKeyStore.storeWrappedDek(_sessionKek!),
      );
      _quickUnlockEnabled = true;
    }
  }

  ImportMergeSummary _buildImportSummary(VaultData incoming) {
    if (!_hasVault) {
      return ImportMergeSummary(
        incomingItems: incoming.items.length,
        newItems: incoming.activeItems.length,
        updatedItems: 0,
        deletedItems: incoming.items.where((item) => item.isDeleted).length,
        unchangedItems: 0,
        replacesLocalVault: true,
        details: incoming.items
            .map(
              (item) => ImportChangeDetail(
                id: item.id,
                title: item.title,
                kind: item.isDeleted
                    ? ImportChangeKind.deletedItem
                    : ImportChangeKind.newItem,
                incomingUpdatedAt: item.updatedAt,
              ),
            )
            .toList(),
      );
    }

    var newItems = 0;
    var updatedItems = 0;
    var deletedItems = 0;
    var unchangedItems = 0;
    final details = <ImportChangeDetail>[];
    final currentById = <String, VaultItem>{
      for (final item in _vaultData.items) item.id: item,
    };
    for (final incomingItem in incoming.items) {
      final current = currentById[incomingItem.id];
      if (current == null) {
        if (incomingItem.isDeleted) {
          deletedItems++;
          details.add(
            ImportChangeDetail(
              id: incomingItem.id,
              title: incomingItem.title,
              kind: ImportChangeKind.deletedItem,
              incomingUpdatedAt: incomingItem.updatedAt,
            ),
          );
        } else {
          newItems++;
          details.add(
            ImportChangeDetail(
              id: incomingItem.id,
              title: incomingItem.title,
              kind: ImportChangeKind.newItem,
              incomingUpdatedAt: incomingItem.updatedAt,
            ),
          );
        }
        continue;
      }
      if (incomingItem.updatedAt.isAfter(current.updatedAt)) {
        if (incomingItem.isDeleted && !current.isDeleted) {
          deletedItems++;
          details.add(
            ImportChangeDetail(
              id: incomingItem.id,
              title: incomingItem.title,
              kind: ImportChangeKind.deletedItem,
              incomingUpdatedAt: incomingItem.updatedAt,
              localUpdatedAt: current.updatedAt,
            ),
          );
        } else {
          updatedItems++;
          details.add(
            ImportChangeDetail(
              id: incomingItem.id,
              title: incomingItem.title,
              kind: ImportChangeKind.updatedItem,
              incomingUpdatedAt: incomingItem.updatedAt,
              localUpdatedAt: current.updatedAt,
            ),
          );
        }
      } else {
        unchangedItems++;
        details.add(
          ImportChangeDetail(
            id: incomingItem.id,
            title: incomingItem.title,
            kind: ImportChangeKind.unchangedItem,
            incomingUpdatedAt: incomingItem.updatedAt,
            localUpdatedAt: current.updatedAt,
          ),
        );
      }
    }

    return ImportMergeSummary(
      incomingItems: incoming.items.length,
      newItems: newItems,
      updatedItems: updatedItems,
      deletedItems: deletedItems,
      unchangedItems: unchangedItems,
      replacesLocalVault: false,
      details: details,
    );
  }

  void _scheduleLanAutoSync() {
    if (_runningFlutterTests) {
      return;
    }
    _lanAutoHostSuppressed = false;
    _lanAutoSyncTimer?.cancel();
    _lanAutoSyncTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => unawaited(_runLanAutoSync()),
    );
    unawaited(_runLanAutoSync());
  }

  bool get _runningFlutterTests =>
      Platform.environment['FLUTTER_TEST'] == 'true';

  Future<void> _runLanAutoSync() async {
    if (_disposed || !_isUnlocked || _lanAutoSyncInFlight) {
      return;
    }
    _lanAutoSyncInFlight = true;
    try {
      await _ensureLanAutoHost();
      final peers = await _discoverPeers(timeout: const Duration(seconds: 1));
      if (_disposed || !_isUnlocked) {
        return;
      }
      _lanSyncPeers = peers;
      _notifyListeners();

      final currentMetadata = _document?.metadata;
      final currentKek = _sessionKek;
      if (currentMetadata == null || currentKek == null) {
        return;
      }
      final savedPeers = await _pairingStore.loadPeers();
      for (final peer in peers) {
        if (peer.accessToken == null ||
            peer.vaultId != currentMetadata.vaultId) {
          continue;
        }
        final savedPeer = savedPeers
            .where((candidate) => candidate.deviceId == peer.deviceId)
            .firstOrNull;
        // revision is scoped to each peer. Comparing it with our own revision
        // skips legitimate changes made independently on both devices.
        if (savedPeer != null && peer.revision <= savedPeer.revision) {
          continue;
        }
        await _autoMergePeer(peer, currentKek);
      }
    } on Object {
      // Automatic sync is opportunistic. Manual pairing remains available if
      // a network changes or a peer needs its master password again.
    } finally {
      _lanAutoSyncInFlight = false;
    }
  }

  Future<void> _ensureLanAutoHost() async {
    if (_lanAutoHostSuppressed || _lanSyncHost != null || !_isUnlocked) {
      return;
    }
    final rawBytes = await _repository.loadRaw();
    if (rawBytes == null) {
      return;
    }
    _lanSyncHost = await _lanSyncService.startHost(
      documentBytes: rawBytes,
      authorizationKey: _requireSessionKek(),
      onMerge: _receiveLanMerge,
    );
    _notifyListeners();
  }

  Future<void> _autoMergePeer(LanSyncPeer peer, Uint8List currentKek) async {
    final generation = _sessionGeneration;
    final operation = _mutationTail.then((_) async {
      _ensureSessionCurrent(generation);
      final result = await _lanSyncService.downloadDetailed(
        peer: peer,
        accessToken: peer.accessToken,
      );
      _ensureSessionCurrent(generation);
      final importedDocument = EncryptedVaultDocument.decode(result.bytes);
      if (importedDocument.metadata?.vaultId != _document?.metadata?.vaultId) {
        return;
      }
      final importedSession = await _cryptoService.openVaultWithKek(
        document: importedDocument,
        keyEncryptionKey: currentKek,
      );
      _ensureSessionCurrent(generation);
      final merged = _vaultData.merge(importedSession.vaultData);
      if (_vaultFingerprint(merged) != _vaultFingerprint(_vaultData)) {
        await _saveState(
          vaultData: merged,
          keyEncryptionKey: currentKek,
          revisionFloor: (importedDocument.metadata?.revision ?? 0) + 1,
        );
      }
      final deviceId = result.deviceId ?? peer.deviceId;
      final accessToken = result.accessToken ?? peer.accessToken;
      if (deviceId != null && accessToken != null) {
        await _pairingStore.savePeer(
          LanPairingRecord(
            deviceId: deviceId,
            deviceName: peer.deviceName,
            address: peer.address,
            port: peer.port,
            vaultId: peer.vaultId,
            accessToken: accessToken,
            revision: result.revision ?? peer.revision,
            lastSeen: DateTime.now(),
          ),
        );
      }
    });
    _mutationTail = operation.then<void>((_) {}).catchError((_) {});
    await operation;
  }

  void _restartAutoLockTimer() {
    _autoLockTimer?.cancel();
    _autoLockTimer = Timer(_autoLockDuration, () {
      if (_isUnlocked) {
        lock();
      }
    });
  }

  Future<T> _withExternalUi<T>(Future<T> Function() action) async {
    _externalUiDepth++;
    try {
      return await action();
    } finally {
      _externalUiDepth--;
    }
  }

  void _notifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<VaultOperationResult> _runOperation(
    Future<void> Function() action, {
    bool setRemoteError = false,
  }) {
    return _runMutation(() async {
      try {
        await action();
        if (setRemoteError) {
          _remoteSyncError = null;
        }
      } catch (error) {
        if (setRemoteError) {
          _remoteSyncError = error.toString();
        }
        rethrow;
      }
    });
  }

  Future<VaultOperationResult> _runMutation(Future<void> Function() action) {
    final sessionGeneration = _sessionGeneration;
    final operation = _mutationTail.then(
      (_) => _run(() async {
        _ensureSessionCurrent(sessionGeneration);
        await action();
      }),
    );
    _mutationTail = operation.then<void>((_) {});
    return operation;
  }

  Future<VaultOperationResult> _run(Future<void> Function() action) async {
    _busy = true;
    _message = null;
    _notifyListeners();
    try {
      await action();
      return const VaultOperationResult.success();
    } catch (error) {
      _message = error.toString();
      return VaultOperationResult(error: error);
    } finally {
      _busy = false;
      _notifyListeners();
    }
  }

  Future<T?> _runWithResult<T>(Future<T?> Function() action) async {
    _busy = true;
    _message = null;
    _notifyListeners();
    try {
      return await action();
    } catch (error) {
      _message = error.toString();
      return null;
    } finally {
      _busy = false;
      _notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _sessionGeneration++;
    _autoLockTimer?.cancel();
    _lanAutoSyncTimer?.cancel();
    _clearRemoteSession();
    unawaited(_lanSyncHost?.close());
    _lanSyncHost = null;
    _clipboardService.dispose();
    super.dispose();
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
