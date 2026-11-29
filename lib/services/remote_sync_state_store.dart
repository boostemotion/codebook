import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../models/remote_sync_models.dart';
import '../models/vault_models.dart';
import 'remote_sync_crypto_service.dart';

abstract class RemoteSyncStateStore {
  Future<RemoteSyncAccount?> load(Uint8List tokenWrappingKey);

  Future<void> save(RemoteSyncAccount account, Uint8List tokenWrappingKey);

  Future<void> clear();
}

class FileRemoteSyncStateStore implements RemoteSyncStateStore {
  FileRemoteSyncStateStore({
    Directory? directory,
    Future<Directory> Function()? directoryProvider,
    RemoteSyncCryptoService? cryptoService,
  }) : _directory = directory,
       _directoryProvider = directoryProvider,
       _cryptoService = cryptoService ?? RemoteSyncCryptoService();

  static const String _fileName = 'remote-sync-state.json';

  final Directory? _directory;
  final Future<Directory> Function()? _directoryProvider;
  final RemoteSyncCryptoService _cryptoService;
  Future<void> _writeTail = Future<void>.value();

  @override
  Future<RemoteSyncAccount?> load(Uint8List tokenWrappingKey) async {
    final file = await _file();
    final backup = File('${file.path}.bak');
    try {
      if (!await file.exists() && await backup.exists()) {
        await backup.rename(file.path);
      }
      if (!await file.exists()) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Remote sync state must be an object.');
      }
      final version = _readInt(decoded, 'version');
      if (version != remoteSyncStateVersion) {
        throw const FormatException('Unsupported remote sync state version.');
      }
      final baseUri = Uri.parse(_readString(decoded, 'baseUri'));
      final accountId = _readString(decoded, 'accountId');
      final deviceId = _readString(decoded, 'deviceId');
      final deviceName = _readString(decoded, 'deviceName');
      final keyEnvelope = RemoteSyncKeyEnvelope.fromApiJson(
        _readMap(decoded, 'keyEnvelope'),
      );
      final progress = RemoteSyncProgress.fromJson(
        _readMap(decoded, 'progress'),
      );
      final localKeyCacheJson = decoded['localKeyCache'];
      final localKeyCache = localKeyCacheJson == null
          ? null
          : RemoteSyncLocalKeyCache.fromJson(_asMap(localKeyCacheJson));
      final autoSyncEnabled = _readOptionalBool(decoded, 'autoSyncEnabled');
      final wrappedToken = CipherPayload.fromJson(
        _readMap(decoded, 'deviceToken'),
      );
      final tokenBytes = await _cryptoService.decryptSecret(
        payload: wrappedToken,
        wrappingKey: tokenWrappingKey,
        aad: RemoteSyncCryptoService.deviceTokenAad(
          baseUri: baseUri,
          accountId: accountId,
          deviceId: deviceId,
        ),
      );
      final account = RemoteSyncAccount(
        baseUri: baseUri,
        accountId: accountId,
        deviceId: deviceId,
        deviceName: deviceName,
        deviceToken: utf8.decode(tokenBytes),
        keyEnvelope: keyEnvelope,
        progress: progress,
        localKeyCache: localKeyCache,
        autoSyncEnabled: autoSyncEnabled,
      );
      account.validate();
      return account;
    } on RemoteSyncStateException {
      rethrow;
    } on RemoteSyncException {
      throw const RemoteSyncStateException('远程同步配置损坏或当前会话无法解开设备凭据。');
    } on Object {
      throw const RemoteSyncStateException('远程同步配置损坏或当前会话无法解开设备凭据。');
    }
  }

  @override
  Future<void> save(RemoteSyncAccount account, Uint8List tokenWrappingKey) {
    account.validate();
    return _serializeWrite(() async {
      final wrappedToken = await _cryptoService.encryptSecret(
        plaintext: utf8.encode(account.deviceToken),
        wrappingKey: tokenWrappingKey,
        aad: RemoteSyncCryptoService.deviceTokenAad(
          baseUri: account.baseUri,
          accountId: account.accountId,
          deviceId: account.deviceId,
        ),
      );
      final payload = jsonEncode({
        'version': remoteSyncStateVersion,
        'baseUri': account.baseUri.toString(),
        'accountId': account.accountId,
        'deviceId': account.deviceId,
        'deviceName': account.deviceName,
        'keyEnvelope': account.keyEnvelope.toApiJson(),
        'deviceToken': wrappedToken.toJson(),
        'progress': account.progress.toJson(),
        'autoSyncEnabled': account.autoSyncEnabled,
        if (account.localKeyCache != null)
          'localKeyCache': account.localKeyCache!.toJson(),
      });
      final file = await _file();
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(payload, flush: true);
      await _activate(temporary, file);
    });
  }

  @override
  Future<void> clear() => _serializeWrite(() async {
    final file = await _file();
    for (final candidate in [
      file,
      File('${file.path}.tmp'),
      File('${file.path}.bak'),
    ]) {
      if (await candidate.exists()) {
        await candidate.delete();
      }
    }
  });

  Future<void> _activate(File temporary, File target) async {
    final backup = File('${target.path}.bak');
    if (await backup.exists()) {
      await backup.delete();
    }
    final hadTarget = await target.exists();
    if (hadTarget) {
      await target.rename(backup.path);
    }
    try {
      await temporary.rename(target.path);
      if (await backup.exists()) {
        await backup.delete();
      }
    } catch (_) {
      if (hadTarget && await backup.exists() && !await target.exists()) {
        await backup.rename(target.path);
      }
      if (await temporary.exists()) {
        await temporary.delete();
      }
      rethrow;
    }
  }

  Future<void> _serializeWrite(Future<void> Function() action) {
    final operation = _writeTail.then((_) => action());
    _writeTail = operation.catchError((_) {});
    return operation;
  }

  Future<File> _file() async {
    final directory =
        _directory ??
        await (_directoryProvider?.call() ?? getApplicationSupportDirectory());
    return File('${directory.path}${Platform.pathSeparator}$_fileName');
  }
}

class MemoryRemoteSyncStateStore implements RemoteSyncStateStore {
  RemoteSyncAccount? account;

  @override
  Future<void> clear() async {
    account = null;
  }

  @override
  Future<RemoteSyncAccount?> load(Uint8List tokenWrappingKey) async => account;

  @override
  Future<void> save(
    RemoteSyncAccount account,
    Uint8List tokenWrappingKey,
  ) async {
    account.validate();
    this.account = account;
  }
}

int _readInt(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is int) {
    return value;
  }
  throw FormatException('Invalid remote sync state field: $key');
}

String _readString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is String && value.isNotEmpty) {
    return value;
  }
  throw FormatException('Invalid remote sync state field: $key');
}

Map<String, dynamic> _readMap(Map<String, dynamic> json, String key) {
  return _asMap(json[key]);
}

bool _readOptionalBool(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) {
    return false;
  }
  if (value is bool) {
    return value;
  }
  throw FormatException('Invalid remote sync state field: $key');
}

Map<String, dynamic> _asMap(Object? value) {
  if (value is Map<String, dynamic>) {
    return value;
  }
  throw const FormatException('Invalid remote sync state object field.');
}
