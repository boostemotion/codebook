import 'dart:convert';
import 'dart:typed_data';

import 'vault_models.dart';

const int remoteSyncProtocolVersion = 1;
const int remoteSyncDocumentVersion = 1;
const int remoteSyncStateVersion = 1;
const int remoteSyncKeyMaterialLength = 32;
const int remoteSyncMaxDocumentBytes = 16 * 1024 * 1024;
const int remoteSyncMaxJsonBytes = 1024 * 1024;
const String remoteSyncKeyAlgorithm = vaultKdfAlgorithmArgon2id;
const String remoteSyncCipherAlgorithm = 'xchacha20-poly1305';

final RegExp _remoteSyncHashPattern = RegExp(r'^[0-9a-f]{64}$');

class RemoteSyncKeyEnvelope {
  const RemoteSyncKeyEnvelope({
    required this.kdf,
    required this.wrappedSyncDek,
    required this.keyGeneration,
    this.envelopeRevision = 1,
  });

  final KdfConfig kdf;
  final Uint8List wrappedSyncDek;
  final int keyGeneration;
  final int envelopeRevision;

  void validate() {
    kdf.validate();
    if (wrappedSyncDek.isEmpty || wrappedSyncDek.length > 4096) {
      throw const FormatException('Remote sync key envelope is invalid.');
    }
    if (keyGeneration < 1) {
      throw const FormatException('Remote sync key generation is invalid.');
    }
    if (envelopeRevision < 1) {
      throw const FormatException('Remote sync envelope revision is invalid.');
    }
  }

  Map<String, dynamic> toApiJson() => {
    'algorithm': remoteSyncKeyAlgorithm,
    'memoryKiB': kdf.memoryKiB,
    'iterations': kdf.iterations,
    'parallelism': kdf.parallelism,
    'salt': base64Encode(kdf.salt),
    'wrappedSyncDek': base64Encode(wrappedSyncDek),
    'keyGeneration': keyGeneration,
    'envelopeRevision': envelopeRevision,
  };

  factory RemoteSyncKeyEnvelope.fromApiJson(Map<String, dynamic> json) {
    final algorithm = _readString(json, 'algorithm');
    if (algorithm != remoteSyncKeyAlgorithm) {
      throw const FormatException('Unsupported remote sync KDF algorithm.');
    }
    final envelope = RemoteSyncKeyEnvelope(
      kdf: KdfConfig(
        memoryKiB: _readPositiveInt(json, 'memoryKiB'),
        iterations: _readPositiveInt(json, 'iterations'),
        parallelism: _readPositiveInt(json, 'parallelism'),
        salt: _readBytes(json, 'salt'),
      ),
      wrappedSyncDek: _readBytes(json, 'wrappedSyncDek'),
      keyGeneration: _readPositiveInt(json, 'keyGeneration'),
      envelopeRevision: _readOptionalPositiveInt(
        json,
        'envelopeRevision',
        fallback: 1,
      ),
    );
    envelope.validate();
    return envelope;
  }
}

class RemoteSyncLocalKeyCache {
  const RemoteSyncLocalKeyCache({
    required this.keyGeneration,
    required this.wrappedSyncDek,
  });

  final int keyGeneration;
  final CipherPayload wrappedSyncDek;

  void validate() {
    if (keyGeneration < 1) {
      throw const FormatException(
        'Local remote sync key generation is invalid.',
      );
    }
    if (wrappedSyncDek.nonce.length != xchacha20NonceLength ||
        wrappedSyncDek.mac.length != poly1305MacLength ||
        wrappedSyncDek.cipherText.isEmpty) {
      throw const FormatException('Local remote sync key cache is invalid.');
    }
  }

  Map<String, dynamic> toJson() => {
    'keyGeneration': keyGeneration,
    'wrappedSyncDek': wrappedSyncDek.toJson(),
  };

  factory RemoteSyncLocalKeyCache.fromJson(Map<String, dynamic> json) {
    final cache = RemoteSyncLocalKeyCache(
      keyGeneration: _readPositiveInt(json, 'keyGeneration'),
      wrappedSyncDek: CipherPayload.fromJson(_readMap(json, 'wrappedSyncDek')),
    );
    cache.validate();
    return cache;
  }
}

class RemoteVaultDocument {
  const RemoteVaultDocument({
    required this.accountId,
    required this.keyGeneration,
    required this.revision,
    required this.parentHash,
    required this.payload,
    required this.createdAt,
  });

  final String accountId;
  final int keyGeneration;
  final int revision;
  final String parentHash;
  final CipherPayload payload;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
    'version': remoteSyncDocumentVersion,
    'algorithm': remoteSyncCipherAlgorithm,
    'accountId': accountId,
    'keyGeneration': keyGeneration,
    'revision': revision,
    'parentHash': parentHash,
    'payload': payload.toJson(),
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  Uint8List encode() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));

  factory RemoteVaultDocument.decode(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > remoteSyncMaxDocumentBytes) {
      throw const FormatException('Remote vault document size is invalid.');
    }
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Remote vault document must be an object.');
      }
      return RemoteVaultDocument.fromJson(decoded);
    } on FormatException {
      rethrow;
    } on Object {
      throw const FormatException('Remote vault document is not valid JSON.');
    }
  }

  factory RemoteVaultDocument.fromJson(Map<String, dynamic> json) {
    final version = _readPositiveInt(json, 'version');
    if (version != remoteSyncDocumentVersion) {
      throw const FormatException('Unsupported remote vault document version.');
    }
    final algorithm = _readString(json, 'algorithm');
    if (algorithm != remoteSyncCipherAlgorithm) {
      throw const FormatException('Unsupported remote vault cipher.');
    }
    final document = RemoteVaultDocument(
      accountId: _readString(json, 'accountId'),
      keyGeneration: _readPositiveInt(json, 'keyGeneration'),
      revision: _readPositiveInt(json, 'revision'),
      parentHash: _readOptionalString(json, 'parentHash'),
      payload: CipherPayload.fromJson(_readMap(json, 'payload')),
      createdAt: _readDateTime(json, 'createdAt'),
    );
    document.validate();
    return document;
  }

  void validate() {
    if (accountId.isEmpty || accountId.length > 128) {
      throw const FormatException('Remote vault account ID is invalid.');
    }
    if (keyGeneration < 1 || revision < 1) {
      throw const FormatException('Remote vault revision metadata is invalid.');
    }
    if (parentHash.isNotEmpty && !_remoteSyncHashPattern.hasMatch(parentHash)) {
      throw const FormatException('Remote vault parent hash is invalid.');
    }
    if (payload.nonce.length != xchacha20NonceLength ||
        payload.mac.length != poly1305MacLength ||
        payload.cipherText.isEmpty) {
      throw const FormatException('Remote vault ciphertext is invalid.');
    }
  }
}

class RemoteSyncHead {
  const RemoteSyncHead({
    required this.revision,
    required this.hash,
    this.updatedAt,
  });

  static const empty = RemoteSyncHead(revision: 0, hash: '');

  final int revision;
  final String hash;
  final DateTime? updatedAt;

  bool get isEmpty => revision == 0;

  Map<String, dynamic> toJson() => {
    'revision': revision,
    'hash': hash,
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
  };

  factory RemoteSyncHead.fromJson(Map<String, dynamic> json) {
    final head = RemoteSyncHead(
      revision: _readNonNegativeInt(json, 'revision'),
      hash: json['hash'] is String ? json['hash'] as String : '',
      updatedAt: json['updatedAt'] == null
          ? null
          : _readDateTime(json, 'updatedAt'),
    );
    head.validate();
    return head;
  }

  void validate() {
    if (revision == 0 && hash.isNotEmpty) {
      throw const FormatException(
        'Empty remote vault head must not have a hash.',
      );
    }
    if (revision > 0 && !_remoteSyncHashPattern.hasMatch(hash)) {
      throw const FormatException('Remote vault head hash is invalid.');
    }
  }
}

class RemoteSyncProgress {
  const RemoteSyncProgress({
    required this.revision,
    required this.hash,
    this.lastSyncedAt,
  });

  static const empty = RemoteSyncProgress(revision: 0, hash: '');

  final int revision;
  final String hash;
  final DateTime? lastSyncedAt;

  RemoteSyncProgress copyWith({
    int? revision,
    String? hash,
    DateTime? lastSyncedAt,
  }) => RemoteSyncProgress(
    revision: revision ?? this.revision,
    hash: hash ?? this.hash,
    lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
  );

  factory RemoteSyncProgress.fromJson(Map<String, dynamic> json) {
    final progress = RemoteSyncProgress(
      revision: _readNonNegativeInt(json, 'revision'),
      hash: json['hash'] is String ? json['hash'] as String : '',
      lastSyncedAt: json['lastSyncedAt'] == null
          ? null
          : _readDateTime(json, 'lastSyncedAt'),
    );
    progress.validate();
    return progress;
  }

  Map<String, dynamic> toJson() => {
    'revision': revision,
    'hash': hash,
    if (lastSyncedAt != null)
      'lastSyncedAt': lastSyncedAt!.toUtc().toIso8601String(),
  };

  void validate() {
    if (revision == 0 && hash.isNotEmpty) {
      throw const FormatException('Empty sync progress must not have a hash.');
    }
    if (revision > 0 && !_remoteSyncHashPattern.hasMatch(hash)) {
      throw const FormatException('Sync progress hash is invalid.');
    }
  }
}

class RemoteSyncAccount {
  const RemoteSyncAccount({
    required this.baseUri,
    required this.accountId,
    required this.deviceId,
    required this.deviceName,
    required this.deviceToken,
    required this.keyEnvelope,
    this.progress = RemoteSyncProgress.empty,
    this.localKeyCache,
    this.autoSyncEnabled = false,
  });

  final Uri baseUri;
  final String accountId;
  final String deviceId;
  final String deviceName;
  final String deviceToken;
  final RemoteSyncKeyEnvelope keyEnvelope;
  final RemoteSyncProgress progress;
  final RemoteSyncLocalKeyCache? localKeyCache;
  final bool autoSyncEnabled;

  RemoteSyncAccount copyWith({
    String? deviceName,
    String? deviceToken,
    RemoteSyncKeyEnvelope? keyEnvelope,
    RemoteSyncProgress? progress,
    RemoteSyncLocalKeyCache? localKeyCache,
    bool clearLocalKeyCache = false,
    bool? autoSyncEnabled,
  }) => RemoteSyncAccount(
    baseUri: baseUri,
    accountId: accountId,
    deviceId: deviceId,
    deviceName: deviceName ?? this.deviceName,
    deviceToken: deviceToken ?? this.deviceToken,
    keyEnvelope: keyEnvelope ?? this.keyEnvelope,
    progress: progress ?? this.progress,
    localKeyCache: clearLocalKeyCache
        ? null
        : localKeyCache ?? this.localKeyCache,
    autoSyncEnabled: autoSyncEnabled ?? this.autoSyncEnabled,
  );

  void validate() {
    validateRemoteSyncBaseUri(baseUri);
    if (accountId.isEmpty || accountId.length > 128) {
      throw const FormatException('Remote sync account ID is invalid.');
    }
    if (deviceId.isEmpty || deviceId.length > 128) {
      throw const FormatException('Remote sync device ID is invalid.');
    }
    if (deviceName.isEmpty || deviceName.length > 128) {
      throw const FormatException('Remote sync device name is invalid.');
    }
    if (deviceToken.length < 32 || deviceToken.length > 256) {
      throw const FormatException('Remote sync device token is invalid.');
    }
    keyEnvelope.validate();
    progress.validate();
    final cache = localKeyCache;
    if (cache != null) {
      cache.validate();
      if (cache.keyGeneration != keyEnvelope.keyGeneration) {
        throw const FormatException(
          'Local remote sync key cache does not match the key envelope.',
        );
      }
    }
  }
}

class RemoteSyncDevice {
  const RemoteSyncDevice({
    required this.id,
    required this.name,
    required this.status,
    required this.createdAt,
    required this.lastSeenAt,
    this.revokedAt,
  });

  final String id;
  final String name;
  final String status;
  final DateTime createdAt;
  final DateTime lastSeenAt;
  final DateTime? revokedAt;

  RemoteSyncDevice copyWith({
    String? name,
    String? status,
    DateTime? lastSeenAt,
    DateTime? revokedAt,
  }) => RemoteSyncDevice(
    id: id,
    name: name ?? this.name,
    status: status ?? this.status,
    createdAt: createdAt,
    lastSeenAt: lastSeenAt ?? this.lastSeenAt,
    revokedAt: revokedAt ?? this.revokedAt,
  );

  factory RemoteSyncDevice.fromJson(Map<String, dynamic> json) {
    final status = _readString(json, 'status');
    if (status != 'active' && status != 'revoked') {
      throw const FormatException('Remote sync device status is invalid.');
    }
    return RemoteSyncDevice(
      id: _readString(json, 'id'),
      name: _readString(json, 'name'),
      status: status,
      createdAt: _readDateTime(json, 'createdAt'),
      lastSeenAt: _readDateTime(json, 'lastSeenAt'),
      revokedAt: json['revokedAt'] == null
          ? null
          : _readDateTime(json, 'revokedAt'),
    );
  }
}

class RemoteSyncServerInfo {
  const RemoteSyncServerInfo({
    required this.name,
    required this.version,
    required this.protocolVersion,
    required this.maxBlobBytes,
  });

  final String name;
  final String version;
  final int protocolVersion;
  final int maxBlobBytes;

  factory RemoteSyncServerInfo.fromJson(Map<String, dynamic> json) =>
      RemoteSyncServerInfo(
        name: _readString(json, 'name'),
        version: _readString(json, 'version'),
        protocolVersion: _readPositiveInt(json, 'protocolVersion'),
        maxBlobBytes: _readPositiveInt(json, 'maxBlobBytes'),
      );
}

class RemoteSyncBootstrapResult {
  const RemoteSyncBootstrapResult({
    required this.accountId,
    required this.device,
    required this.deviceToken,
  });

  final String accountId;
  final RemoteSyncDevice device;
  final String deviceToken;
}

class RemoteSyncPairing {
  const RemoteSyncPairing({
    required this.id,
    required this.code,
    required this.expiresAt,
  });

  final String id;
  final String code;
  final DateTime expiresAt;

  factory RemoteSyncPairing.fromJson(Map<String, dynamic> json) =>
      RemoteSyncPairing(
        id: _readString(json, 'id'),
        code: _readString(json, 'code'),
        expiresAt: _readDateTime(json, 'expiresAt'),
      );
}

class RemoteSyncClaimResult {
  const RemoteSyncClaimResult({
    required this.accountId,
    required this.device,
    required this.deviceToken,
  });

  final String accountId;
  final RemoteSyncDevice device;
  final String deviceToken;
}

class RemoteSyncRevision {
  const RemoteSyncRevision({
    required this.bytes,
    required this.revision,
    required this.hash,
    required this.parentHash,
  });

  final Uint8List bytes;
  final int revision;
  final String hash;
  final String parentHash;
}

class RemoteSyncResult {
  const RemoteSyncResult({
    required this.account,
    required this.downloaded,
    required this.localUpdated,
    required this.uploaded,
    required this.conflictRetries,
  });

  final RemoteSyncAccount account;
  final bool downloaded;
  final bool localUpdated;
  final bool uploaded;
  final int conflictRetries;
}

class RemoteSyncException implements Exception {
  const RemoteSyncException(this.message);

  final String message;

  @override
  String toString() => message;
}

class RemoteSyncConfigurationException extends RemoteSyncException {
  const RemoteSyncConfigurationException(super.message);
}

class RemoteSyncCryptoException extends RemoteSyncException {
  const RemoteSyncCryptoException(super.message);
}

class RemoteSyncStateException extends RemoteSyncException {
  const RemoteSyncStateException(super.message);
}

class RemoteSyncHttpException extends RemoteSyncException {
  const RemoteSyncHttpException({
    required this.statusCode,
    required this.code,
    required String message,
  }) : super(message);

  final int statusCode;
  final String code;
}

class RemoteSyncConflictException extends RemoteSyncHttpException {
  const RemoteSyncConflictException({
    required super.code,
    required super.message,
    required this.head,
  }) : super(statusCode: 409);

  final RemoteSyncHead head;
}

class RemoteSyncRollbackException extends RemoteSyncException {
  const RemoteSyncRollbackException(super.message);
}

void validateRemoteSyncBaseUri(Uri baseUri) {
  if (!baseUri.hasScheme || baseUri.host.isEmpty) {
    throw const FormatException('Remote sync server URL is invalid.');
  }
  if (baseUri.hasQuery || baseUri.hasFragment) {
    throw const FormatException(
      'Remote sync server URL must not contain a query or fragment.',
    );
  }
  if (baseUri.userInfo.isNotEmpty) {
    throw const FormatException(
      'Remote sync server URL must not contain credentials.',
    );
  }
  if (baseUri.scheme == 'https') {
    return;
  }
  if (baseUri.scheme == 'http' && _isLoopbackHost(baseUri.host)) {
    return;
  }
  throw const FormatException(
    'Remote sync requires HTTPS except for loopback development.',
  );
}

bool _isLoopbackHost(String host) {
  final normalized = host.toLowerCase();
  return normalized == 'localhost' ||
      normalized == '127.0.0.1' ||
      normalized == '::1';
}

int _readPositiveInt(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is int && value > 0) {
    return value;
  }
  throw FormatException('Invalid remote sync field: $key');
}

int _readNonNegativeInt(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is int && value >= 0) {
    return value;
  }
  throw FormatException('Invalid remote sync field: $key');
}

int _readOptionalPositiveInt(
  Map<String, dynamic> json,
  String key, {
  required int fallback,
}) {
  final value = json[key];
  if (value == null) {
    return fallback;
  }
  if (value is int && value > 0) {
    return value;
  }
  throw FormatException('Invalid remote sync field: $key');
}

String _readString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is String && value.isNotEmpty) {
    return value;
  }
  throw FormatException('Invalid remote sync field: $key');
}

String _readOptionalString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) {
    return '';
  }
  if (value is String) {
    return value;
  }
  throw FormatException('Invalid remote sync field: $key');
}

Map<String, dynamic> _readMap(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is Map<String, dynamic>) {
    return value;
  }
  throw FormatException('Invalid remote sync field: $key');
}

Uint8List _readBytes(Map<String, dynamic> json, String key) {
  final value = _readString(json, key);
  try {
    return Uint8List.fromList(base64Decode(value));
  } on FormatException {
    throw FormatException('Invalid base64 remote sync field: $key');
  }
}

DateTime _readDateTime(Map<String, dynamic> json, String key) {
  final value = _readString(json, key);
  try {
    return DateTime.parse(value).toUtc();
  } on FormatException {
    throw FormatException('Invalid remote sync date field: $key');
  }
}
