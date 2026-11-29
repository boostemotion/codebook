import 'dart:convert';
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
}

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
