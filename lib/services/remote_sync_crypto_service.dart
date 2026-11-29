import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../models/remote_sync_models.dart';
import '../models/vault_models.dart';
import 'crypto_service.dart';

typedef RemoteSyncKeyDeriver =
    Future<Uint8List> Function(String password, KdfConfig kdf);

class RemoteSyncKeyMaterial {
  RemoteSyncKeyMaterial({
    Uint8List? syncKek,
    required Uint8List syncDek,
    required this.keyGeneration,
  }) : syncKek = syncKek == null ? Uint8List(0) : Uint8List.fromList(syncKek),
       syncDek = Uint8List.fromList(syncDek) {
    if ((this.syncKek.isNotEmpty &&
            this.syncKek.length != remoteSyncKeyMaterialLength) ||
        this.syncDek.length != remoteSyncKeyMaterialLength ||
        keyGeneration < 1) {
      clear();
      throw const FormatException('Remote sync key material is invalid.');
    }
  }

  final Uint8List syncKek;
  final Uint8List syncDek;
  final int keyGeneration;
  bool _cleared = false;

  bool get isCleared => _cleared;
  bool get hasSyncKek =>
      syncKek.length == remoteSyncKeyMaterialLength && !_cleared;

  void clear() {
    if (_cleared) {
      return;
    }
    syncKek.fillRange(0, syncKek.length, 0);
    syncDek.fillRange(0, syncDek.length, 0);
    _cleared = true;
  }
}

class RemoteSyncKeyEnvelopeBundle {
  const RemoteSyncKeyEnvelopeBundle({
    required this.envelope,
    required this.keyMaterial,
    required this.rotationVerifier,
  });

  final RemoteSyncKeyEnvelope envelope;
  final RemoteSyncKeyMaterial keyMaterial;
  final Uint8List rotationVerifier;
}

class RemoteSyncCryptoService {
  RemoteSyncCryptoService({
    Cryptography? cryptography,
    RemoteSyncKeyDeriver? keyDeriver,
  }) : _cryptography = cryptography ?? Cryptography.instance,
       _keyDeriver =
           keyDeriver ??
           CryptoService(
             cryptography: cryptography ?? Cryptography.instance,
           ).deriveKekBytes;

  static const int _argonMemoryKiB = 64 * 1024;
  static const int _argonIterations = 3;
  static const int _argonParallelism = 1;
  static final Random _random = Random.secure();

  final Cryptography _cryptography;
  final RemoteSyncKeyDeriver _keyDeriver;

  Cipher get _cipher => _cryptography.xchacha20Poly1305Aead();

  Future<RemoteSyncKeyEnvelopeBundle> createKeyEnvelope(
    String password, {
    KdfConfig? kdfOverride,
  }) async {
    _requirePassword(password);
    final kdf =
        kdfOverride ??
        KdfConfig(
          memoryKiB: _argonMemoryKiB,
          iterations: _argonIterations,
          parallelism: _argonParallelism,
          salt: _randomBytes(vaultKdfSaltLength),
        );
    kdf.validate();
    final syncKek = await _keyDeriver(password, kdf);
    final syncDek = _randomBytes(remoteSyncKeyMaterialLength);
    final placeholder = RemoteSyncKeyEnvelope(
      kdf: kdf,
      wrappedSyncDek: Uint8List.fromList(const [1]),
      keyGeneration: 1,
    );
    final wrapped = await encryptSecret(
      plaintext: syncDek,
      wrappingKey: syncKek,
      aad: keyEnvelopeAad(placeholder),
    );
    final envelope = RemoteSyncKeyEnvelope(
      kdf: kdf,
      wrappedSyncDek: Uint8List.fromList(
        utf8.encode(jsonEncode(wrapped.toJson())),
      ),
      keyGeneration: 1,
    );
    envelope.validate();
    return RemoteSyncKeyEnvelopeBundle(
      envelope: envelope,
      keyMaterial: RemoteSyncKeyMaterial(
        syncKek: syncKek,
        syncDek: syncDek,
        keyGeneration: envelope.keyGeneration,
      ),
      rotationVerifier: await _rotationVerifier(syncDek),
    );
  }

  Future<RemoteSyncKeyEnvelopeBundle> rewrapKeyEnvelope({
    required RemoteSyncKeyMaterial keyMaterial,
    required String newPassword,
    required int envelopeRevision,
    KdfConfig? kdfOverride,
  }) async {
    _requirePassword(newPassword);
    _ensureKeyMaterialUsable(keyMaterial);
    if (envelopeRevision < 2) {
      throw const RemoteSyncConfigurationException('新的同步密钥信封版本无效。');
    }
    final kdf =
        kdfOverride ??
        KdfConfig(
          memoryKiB: _argonMemoryKiB,
          iterations: _argonIterations,
          parallelism: _argonParallelism,
          salt: _randomBytes(vaultKdfSaltLength),
        );
    kdf.validate();
    final syncKek = await _keyDeriver(newPassword, kdf);
    final placeholder = RemoteSyncKeyEnvelope(
      kdf: kdf,
      wrappedSyncDek: Uint8List.fromList(const [1]),
      keyGeneration: keyMaterial.keyGeneration,
      envelopeRevision: envelopeRevision,
    );
    final wrapped = await encryptSecret(
      plaintext: keyMaterial.syncDek,
      wrappingKey: syncKek,
      aad: keyEnvelopeAad(placeholder),
    );
    final envelope = RemoteSyncKeyEnvelope(
      kdf: kdf,
      wrappedSyncDek: Uint8List.fromList(
        utf8.encode(jsonEncode(wrapped.toJson())),
      ),
      keyGeneration: keyMaterial.keyGeneration,
      envelopeRevision: envelopeRevision,
    );
    envelope.validate();
    return RemoteSyncKeyEnvelopeBundle(
      envelope: envelope,
      keyMaterial: RemoteSyncKeyMaterial(
        syncKek: syncKek,
        syncDek: keyMaterial.syncDek,
        keyGeneration: keyMaterial.keyGeneration,
      ),
      rotationVerifier: await _rotationVerifier(keyMaterial.syncDek),
    );
  }

  Future<RemoteSyncKeyMaterial> openKeyEnvelope({
    required RemoteSyncKeyEnvelope envelope,
    required String password,
  }) async {
    _requirePassword(password);
    envelope.validate();
    try {
      final syncKek = await _keyDeriver(password, envelope.kdf);
      final wrapped = _decodeCipherPayload(envelope.wrappedSyncDek);
      final syncDek = await decryptSecret(
        payload: wrapped,
        wrappingKey: syncKek,
        aad: keyEnvelopeAad(envelope),
      );
      return RemoteSyncKeyMaterial(
        syncKek: syncKek,
        syncDek: syncDek,
        keyGeneration: envelope.keyGeneration,
      );
    } on RemoteSyncCryptoException {
      rethrow;
    } on Object {
      throw const RemoteSyncCryptoException('无法解开同步密钥，请检查主密码或同步密钥信封。');
    }
  }

  Future<Uint8List> rotationVerifierForKeyMaterial(
    RemoteSyncKeyMaterial keyMaterial,
  ) {
    _ensureKeyMaterialUsable(keyMaterial);
    return _rotationVerifier(keyMaterial.syncDek);
  }

  Future<RemoteSyncLocalKeyCache> wrapSyncDekForDevice({
    required Uri baseUri,
    required String accountId,
    required String deviceId,
    required RemoteSyncKeyMaterial keyMaterial,
    required Uint8List tokenWrappingKey,
  }) async {
    _ensureKeyMaterialUsable(keyMaterial);
    _validateWrappingKey(tokenWrappingKey);
    final wrapped = await encryptSecret(
      plaintext: keyMaterial.syncDek,
      wrappingKey: tokenWrappingKey,
      aad: localSyncDekAad(
        baseUri: baseUri,
        accountId: accountId,
        deviceId: deviceId,
        keyGeneration: keyMaterial.keyGeneration,
      ),
    );
    final cache = RemoteSyncLocalKeyCache(
      keyGeneration: keyMaterial.keyGeneration,
      wrappedSyncDek: wrapped,
    );
    cache.validate();
    return cache;
  }

  Future<RemoteSyncKeyMaterial> unwrapSyncDekForDevice({
    required Uri baseUri,
    required String accountId,
    required String deviceId,
    required RemoteSyncLocalKeyCache cache,
    required Uint8List tokenWrappingKey,
  }) async {
    cache.validate();
    _validateWrappingKey(tokenWrappingKey);
    try {
      final syncDek = await decryptSecret(
        payload: cache.wrappedSyncDek,
        wrappingKey: tokenWrappingKey,
        aad: localSyncDekAad(
          baseUri: baseUri,
          accountId: accountId,
          deviceId: deviceId,
          keyGeneration: cache.keyGeneration,
        ),
      );
      return RemoteSyncKeyMaterial(
        syncDek: syncDek,
        keyGeneration: cache.keyGeneration,
      );
    } on RemoteSyncCryptoException {
      rethrow;
    } on Object {
      throw const RemoteSyncCryptoException('本机同步密钥缓存无法解开。');
    }
  }

  Future<Uint8List> encryptVault({
    required VaultData vaultData,
    required String accountId,
    required int revision,
    required String parentHash,
    required RemoteSyncKeyMaterial keyMaterial,
  }) async {
    _ensureKeyMaterialUsable(keyMaterial);
    if (accountId.isEmpty || revision < 1) {
      throw const RemoteSyncConfigurationException('远程同步目标或 revision 无效。');
    }
    if (parentHash.isNotEmpty &&
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(parentHash)) {
      throw const RemoteSyncConfigurationException('远程同步 parent hash 无效。');
    }
    vaultData.validate();
    final createdAt = DateTime.now().toUtc();
    final placeholder = RemoteVaultDocument(
      accountId: accountId,
      keyGeneration: keyMaterial.keyGeneration,
      revision: revision,
      parentHash: parentHash,
      payload: CipherPayload(
        nonce: Uint8List(xchacha20NonceLength),
        cipherText: Uint8List.fromList(const [1]),
        mac: Uint8List(poly1305MacLength),
      ),
      createdAt: createdAt,
    );
    final payload = await encryptSecret(
      plaintext: utf8.encode(jsonEncode(vaultData.toJson())),
      wrappingKey: keyMaterial.syncDek,
      aad: vaultDocumentAad(placeholder),
    );
    return RemoteVaultDocument(
      accountId: accountId,
      keyGeneration: keyMaterial.keyGeneration,
      revision: revision,
      parentHash: parentHash,
      payload: payload,
      createdAt: createdAt,
    ).encode();
  }

  Future<VaultData> decryptVault({
    required Uint8List bytes,
    required String accountId,
    required int expectedRevision,
    required RemoteSyncKeyMaterial keyMaterial,
  }) async {
    _ensureKeyMaterialUsable(keyMaterial);
    final document = RemoteVaultDocument.decode(bytes);
    if (document.accountId != accountId ||
        document.revision != expectedRevision ||
        document.keyGeneration != keyMaterial.keyGeneration) {
      throw const RemoteSyncCryptoException('远程密码库元数据不匹配。');
    }
    try {
      final plaintext = await decryptSecret(
        payload: document.payload,
        wrappingKey: keyMaterial.syncDek,
        aad: vaultDocumentAad(document),
      );
      final decoded = jsonDecode(utf8.decode(plaintext));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Remote vault payload must be an object.');
      }
      final vaultData = VaultData.fromJson(decoded);
      vaultData.validate();
      return vaultData;
    } on RemoteSyncCryptoException {
      rethrow;
    } on Object {
      throw const RemoteSyncCryptoException('远程密码库解密失败或数据格式无效。');
    }
  }

  Future<CipherPayload> encryptSecret({
    required List<int> plaintext,
    required Uint8List wrappingKey,
    required String aad,
  }) async {
    _validateWrappingKey(wrappingKey);
    final nonce = _cipher.newNonce();
    final box = await _cipher.encrypt(
      plaintext,
      secretKey: SecretKey(wrappingKey),
      nonce: nonce,
      aad: utf8.encode(aad),
    );
    return CipherPayload(
      nonce: Uint8List.fromList(box.nonce),
      cipherText: Uint8List.fromList(box.cipherText),
      mac: Uint8List.fromList(box.mac.bytes),
    );
  }

  Future<Uint8List> decryptSecret({
    required CipherPayload payload,
    required Uint8List wrappingKey,
    required String aad,
  }) async {
    _validateWrappingKey(wrappingKey);
    try {
      final box = SecretBox(
        payload.cipherText,
        nonce: payload.nonce,
        mac: Mac(payload.mac),
      );
      final plaintext = await _cipher.decrypt(
        box,
        secretKey: SecretKey(wrappingKey),
        aad: utf8.encode(aad),
      );
      return Uint8List.fromList(plaintext);
    } on SecretBoxAuthenticationError {
      throw const RemoteSyncCryptoException('加密数据认证失败。');
    } on Object {
      throw const RemoteSyncCryptoException('加密数据无法解密。');
    }
  }

  static String keyEnvelopeAad(RemoteSyncKeyEnvelope envelope) => _aad([
    'cipherbook:remote-sync-key-envelope:v1',
    remoteSyncKeyAlgorithm,
    '${envelope.kdf.memoryKiB}',
    '${envelope.kdf.iterations}',
    '${envelope.kdf.parallelism}',
    base64Encode(envelope.kdf.salt),
    '${envelope.keyGeneration}',
    '${envelope.envelopeRevision}',
  ]);

  static String vaultDocumentAad(RemoteVaultDocument document) => _aad([
    'cipherbook:remote-sync-vault:v1',
    document.accountId,
    '${document.keyGeneration}',
    '${document.revision}',
    document.parentHash,
  ]);

  static String deviceTokenAad({
    required Uri baseUri,
    required String accountId,
    required String deviceId,
  }) => _aad([
    'cipherbook:remote-sync-device-token:v1',
    baseUri.toString(),
    accountId,
    deviceId,
  ]);

  static String localSyncDekAad({
    required Uri baseUri,
    required String accountId,
    required String deviceId,
    required int keyGeneration,
  }) => _aad([
    'cipherbook:remote-sync-local-sync-dek:v1',
    baseUri.toString(),
    accountId,
    deviceId,
    '$keyGeneration',
  ]);

  static String _aad(List<String> fields) =>
      fields.map((field) => '${utf8.encode(field).length}:$field').join('|');

  CipherPayload _decodeCipherPayload(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Wrapped remote sync DEK is invalid.');
    }
    final payload = CipherPayload.fromJson(decoded);
    if (payload.nonce.length != xchacha20NonceLength ||
        payload.mac.length != poly1305MacLength ||
        payload.cipherText.isEmpty) {
      throw const FormatException('Wrapped remote sync DEK is invalid.');
    }
    return payload;
  }

  void _ensureKeyMaterialUsable(RemoteSyncKeyMaterial keyMaterial) {
    if (keyMaterial.isCleared ||
        keyMaterial.syncDek.length != remoteSyncKeyMaterialLength) {
      throw const RemoteSyncCryptoException('远程同步会话密钥已清除。');
    }
  }

  void _requirePassword(String password) {
    if (password.trim().isEmpty) {
      throw const RemoteSyncConfigurationException('主密码不能为空。');
    }
  }

  void _validateWrappingKey(Uint8List key) {
    if (key.length != remoteSyncKeyMaterialLength) {
      throw const RemoteSyncCryptoException('同步加密密钥长度无效。');
    }
  }

  Future<Uint8List> _rotationVerifier(Uint8List syncDek) async {
    final mac = await Hmac.sha256().calculateMac(
      utf8.encode('cipherbook:remote-sync-key-rotation-verifier:v1'),
      secretKey: SecretKey(syncDek),
    );
    return Uint8List.fromList(mac.bytes);
  }

  Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var index = 0; index < bytes.length; index++) {
      bytes[index] = _random.nextInt(256);
    }
    return bytes;
  }
}
