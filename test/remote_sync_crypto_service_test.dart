import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cipherbook/models/remote_sync_models.dart';
import 'package:cipherbook/models/vault_models.dart';
import 'package:cipherbook/services/remote_sync_crypto_service.dart';

void main() {
  test('creates and opens a shared remote sync key envelope', () async {
    final crypto = RemoteSyncCryptoService(keyDeriver: _testKeyDeriver);
    final bundle = await crypto.createKeyEnvelope(
      'master-password',
      kdfOverride: _testKdf(),
    );

    final opened = await crypto.openKeyEnvelope(
      envelope: bundle.envelope,
      password: 'master-password',
    );

    expect(opened.syncDek, bundle.keyMaterial.syncDek);
    expect(opened.keyGeneration, 1);
    await expectLater(
      crypto.openKeyEnvelope(
        envelope: bundle.envelope,
        password: 'wrong-password',
      ),
      throwsA(isA<RemoteSyncCryptoException>()),
    );
  });

  test('encrypts and decrypts a remote vault with metadata AAD', () async {
    final crypto = RemoteSyncCryptoService(keyDeriver: _testKeyDeriver);
    final bundle = await crypto.createKeyEnvelope(
      'master-password',
      kdfOverride: _testKdf(),
    );
    final accountId = 'acct_remote_test';
    final vault = _vaultWithTitles(const ['Mail']);

    final bytes = await crypto.encryptVault(
      vaultData: vault,
      accountId: accountId,
      revision: 1,
      parentHash: '',
      keyMaterial: bundle.keyMaterial,
    );
    final document = RemoteVaultDocument.decode(bytes);
    expect(document.accountId, accountId);
    expect(document.revision, 1);

    final opened = await crypto.decryptVault(
      bytes: bytes,
      accountId: accountId,
      expectedRevision: 1,
      keyMaterial: bundle.keyMaterial,
    );
    expect(opened.activeItems.map((item) => item.title), ['Mail']);

    final tampered = RemoteVaultDocument(
      accountId: document.accountId,
      keyGeneration: document.keyGeneration,
      revision: document.revision,
      parentHash: List.filled(64, '0').join(),
      payload: document.payload,
      createdAt: document.createdAt,
    ).encode();
    await expectLater(
      crypto.decryptVault(
        bytes: tampered,
        accountId: accountId,
        expectedRevision: 1,
        keyMaterial: bundle.keyMaterial,
      ),
      throwsA(isA<RemoteSyncCryptoException>()),
    );
  });

  test('rewraps the same sync DEK under a new password envelope', () async {
    final crypto = RemoteSyncCryptoService(keyDeriver: _testKeyDeriver);
    final bundle = await crypto.createKeyEnvelope(
      'old-password',
      kdfOverride: _testKdf(),
    );
    expect(bundle.envelope.envelopeRevision, 1);
    expect(bundle.rotationVerifier, hasLength(32));

    final rotated = await crypto.rewrapKeyEnvelope(
      keyMaterial: bundle.keyMaterial,
      newPassword: 'new-password',
      envelopeRevision: 2,
      kdfOverride: _testKdf(),
    );
    expect(rotated.envelope.envelopeRevision, 2);
    expect(rotated.envelope.keyGeneration, 1);
    expect(rotated.keyMaterial.syncDek, bundle.keyMaterial.syncDek);
    expect(
      await crypto.rotationVerifierForKeyMaterial(rotated.keyMaterial),
      bundle.rotationVerifier,
    );
    expect(
      (await crypto.openKeyEnvelope(
        envelope: rotated.envelope,
        password: 'new-password',
      )).syncDek,
      bundle.keyMaterial.syncDek,
    );
    await expectLater(
      crypto.openKeyEnvelope(
        envelope: rotated.envelope,
        password: 'old-password',
      ),
      throwsA(isA<RemoteSyncCryptoException>()),
    );
  });

  test('wraps the sync DEK for the current device session', () async {
    final crypto = RemoteSyncCryptoService(keyDeriver: _testKeyDeriver);
    final bundle = await crypto.createKeyEnvelope(
      'master-password',
      kdfOverride: _testKdf(),
    );
    final tokenKey = Uint8List.fromList(
      List<int>.generate(32, (index) => index + 1),
    );
    final cache = await crypto.wrapSyncDekForDevice(
      baseUri: Uri.parse('https://sync.example.com'),
      accountId: 'acct_remote_test',
      deviceId: 'dev_windows',
      keyMaterial: bundle.keyMaterial,
      tokenWrappingKey: tokenKey,
    );

    final reopened = await crypto.unwrapSyncDekForDevice(
      baseUri: Uri.parse('https://sync.example.com'),
      accountId: 'acct_remote_test',
      deviceId: 'dev_windows',
      cache: cache,
      tokenWrappingKey: tokenKey,
    );

    expect(reopened.syncDek, bundle.keyMaterial.syncDek);
    expect(reopened.hasSyncKek, isFalse);
    expect(reopened.keyGeneration, bundle.keyMaterial.keyGeneration);
    await expectLater(
      crypto.unwrapSyncDekForDevice(
        baseUri: Uri.parse('https://sync.example.com'),
        accountId: 'acct_remote_test',
        deviceId: 'dev_other',
        cache: cache,
        tokenWrappingKey: tokenKey,
      ),
      throwsA(isA<RemoteSyncCryptoException>()),
    );
  });

  test('clears remote key material after lock', () async {
    final crypto = RemoteSyncCryptoService(keyDeriver: _testKeyDeriver);
    final bundle = await crypto.createKeyEnvelope(
      'master-password',
      kdfOverride: _testKdf(),
    );
    bundle.keyMaterial.clear();

    expect(bundle.keyMaterial.isCleared, isTrue);
    await expectLater(
      crypto.encryptVault(
        vaultData: _vaultWithTitles(const ['Mail']),
        accountId: 'acct_remote_test',
        revision: 1,
        parentHash: '',
        keyMaterial: bundle.keyMaterial,
      ),
      throwsA(isA<RemoteSyncCryptoException>()),
    );
  });

  test('opens the shared Dart and browser wire-format vector', () async {
    final vector =
        jsonDecode(
              File(
                'test/fixtures/remote_sync_wire_vector.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final kdfJson = vector['kdf'] as Map<String, dynamic>;
    final envelopeJson = vector['keyEnvelope'] as Map<String, dynamic>;
    final wrappedJson = envelopeJson['wrappedSyncDek'] as Map<String, dynamic>;
    final salt = _fromHex(kdfJson['saltHex'] as String);
    final envelope = RemoteSyncKeyEnvelope(
      kdf: KdfConfig(
        memoryKiB: envelopeJson['memoryKiB'] as int,
        iterations: envelopeJson['iterations'] as int,
        parallelism: envelopeJson['parallelism'] as int,
        salt: salt,
      ),
      wrappedSyncDek: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'nonce': base64Encode(_fromHex(wrappedJson['nonceHex'] as String)),
            'cipherText': base64Encode(
              _fromHex(wrappedJson['cipherTextHex'] as String),
            ),
            'mac': base64Encode(_fromHex(wrappedJson['macHex'] as String)),
          }),
        ),
      ),
      keyGeneration: envelopeJson['keyGeneration'] as int,
      envelopeRevision: envelopeJson['envelopeRevision'] as int,
    );
    final crypto = RemoteSyncCryptoService();
    final opened = await crypto.openKeyEnvelope(
      envelope: envelope,
      password: kdfJson['password'] as String,
    );

    expect(_toHex(opened.syncKek), kdfJson['derivedKekHex']);
    expect(_toHex(opened.syncDek), vector['syncDekHex']);

    final documentJson = vector['vaultDocument'] as Map<String, dynamic>;
    final payloadJson = documentJson['payload'] as Map<String, dynamic>;
    final document = RemoteVaultDocument(
      accountId: documentJson['accountId'] as String,
      keyGeneration: documentJson['keyGeneration'] as int,
      revision: documentJson['revision'] as int,
      parentHash: documentJson['parentHash'] as String,
      payload: CipherPayload(
        nonce: _fromHex(payloadJson['nonceHex'] as String),
        cipherText: _fromHex(payloadJson['cipherTextHex'] as String),
        mac: _fromHex(payloadJson['macHex'] as String),
      ),
      createdAt: DateTime.parse(documentJson['createdAt'] as String),
    );
    final plaintext = await crypto.decryptSecret(
      payload: document.payload,
      wrappingKey: opened.syncDek,
      aad: RemoteSyncCryptoService.vaultDocumentAad(document),
    );
    expect(utf8.decode(plaintext), vector['vaultPlaintextJson']);

    final vault = await crypto.decryptVault(
      bytes: document.encode(),
      accountId: document.accountId,
      expectedRevision: document.revision,
      keyMaterial: opened,
    );
    expect(vault.activeItems.map((item) => item.title), ['Cross-language']);
  });
}

Uint8List _fromHex(String value) {
  if (value.length.isOdd) {
    throw const FormatException(
      'Hex input must contain an even number of digits.',
    );
  }
  return Uint8List.fromList([
    for (var index = 0; index < value.length; index += 2)
      int.parse(value.substring(index, index + 2), radix: 16),
  ]);
}

String _toHex(List<int> value) =>
    value.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

Future<Uint8List> _testKeyDeriver(String password, KdfConfig kdf) async {
  final input = <int>[
    ...utf8.encode('cipherbook-remote-sync-test:$password'),
    ...kdf.salt,
    ...utf8.encode(':${kdf.memoryKiB}:${kdf.iterations}:${kdf.parallelism}'),
  ];
  final hash = await Sha256().hash(input);
  return Uint8List.fromList(hash.bytes);
}

KdfConfig _testKdf() => KdfConfig(
  memoryKiB: minVaultKdfMemoryKiB,
  iterations: 1,
  parallelism: 1,
  salt: Uint8List.fromList(List<int>.generate(16, (index) => index + 1)),
);

VaultData _vaultWithTitles(List<String> titles) {
  final timestamp = DateTime(2026, 11, 16);
  return VaultData(
    items: [
      for (final title in titles)
        VaultItem(
          id: 'item-${title.toLowerCase()}',
          title: title,
          username: 'user@example.com',
          password: 'secret-$title',
          url: 'https://example.com',
          notes: '',
          tags: const ['remote'],
          createdAt: timestamp,
          updatedAt: timestamp,
        ),
    ],
    updatedAt: timestamp,
  );
}
