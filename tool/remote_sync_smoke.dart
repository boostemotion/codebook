import 'dart:io';
import 'dart:typed_data';

import 'package:cipherbook/models/remote_sync_models.dart';
import 'package:cipherbook/models/vault_models.dart';
import 'package:cipherbook/services/remote_sync_client.dart';
import 'package:cipherbook/services/remote_sync_crypto_service.dart';

Future<void> main(List<String> args) async {
  final baseUri = Uri.parse(
    args.isNotEmpty
        ? args[0]
        : Platform.environment['CIPHERBOOK_E2E_URL'] ??
              'http://127.0.0.1:18787',
  );
  final bootstrapToken =
      Platform.environment['CIPHERBOOK_E2E_BOOTSTRAP_TOKEN'] ?? '';
  final password = Platform.environment['CIPHERBOOK_E2E_PASSWORD'] ?? '';
  if (bootstrapToken.trim().isEmpty || password.trim().isEmpty) {
    stderr.writeln(
      'Set CIPHERBOOK_E2E_BOOTSTRAP_TOKEN and CIPHERBOOK_E2E_PASSWORD.',
    );
    exitCode = 64;
    return;
  }

  try {
    await _run(
      baseUri: baseUri,
      bootstrapToken: bootstrapToken,
      password: password,
    );
    stdout.writeln('VPS remote sync smoke test passed.');
  } on Object catch (error) {
    stderr.writeln('VPS remote sync smoke test failed: $error');
    exitCode = 1;
  }
}

Future<void> _run({
  required Uri baseUri,
  required String bootstrapToken,
  required String password,
}) async {
  final api = RemoteSyncClient(baseUri: baseUri);
  final crypto = RemoteSyncCryptoService();
  final kdf = KdfConfig(
    memoryKiB: 16384,
    iterations: 1,
    parallelism: 1,
    salt: Uint8List.fromList(List<int>.generate(16, (index) => index + 11)),
  );
  final bundle = await crypto.createKeyEnvelope(password, kdfOverride: kdf);
  final first = await api.bootstrap(
    bootstrapToken: bootstrapToken,
    displayName: 'VPS smoke test',
    deviceName: 'Windows',
    keyEnvelope: bundle.envelope,
    rotationVerifier: bundle.rotationVerifier,
  );

  final pairing = await api.createPairing(first.deviceToken);
  final second = await api.claimPairing(
    code: pairing.code,
    deviceName: 'Android',
  );
  final firstEnvelope = await api.getKeyEnvelope(second.deviceToken);
  final secondKey = await crypto.openKeyEnvelope(
    envelope: firstEnvelope,
    password: password,
  );
  _expectSameKey(secondKey.syncDek, bundle.keyMaterial.syncDek);

  final firstVault = _vaultWithTitles(const ['Windows item']);
  final firstBytes = await crypto.encryptVault(
    vaultData: firstVault,
    accountId: first.accountId,
    revision: 1,
    parentHash: '',
    keyMaterial: bundle.keyMaterial,
  );
  final firstHead = await api.uploadRevision(
    deviceToken: first.deviceToken,
    revision: 1,
    baseRevision: 0,
    parentHash: '',
    bytes: firstBytes,
  );
  final downloadedFirst = await api.downloadRevision(
    deviceToken: second.deviceToken,
    revision: firstHead.revision,
  );
  final openedFirst = await crypto.decryptVault(
    bytes: downloadedFirst.bytes,
    accountId: first.accountId,
    expectedRevision: firstHead.revision,
    keyMaterial: secondKey,
  );
  _expectTitles(openedFirst, const ['Windows item']);

  final secondVault = _vaultWithTitles(const ['Windows item', 'Android item']);
  final secondBytes = await crypto.encryptVault(
    vaultData: secondVault,
    accountId: first.accountId,
    revision: 2,
    parentHash: firstHead.hash,
    keyMaterial: secondKey,
  );
  final secondHead = await api.uploadRevision(
    deviceToken: second.deviceToken,
    revision: 2,
    baseRevision: 1,
    parentHash: firstHead.hash,
    bytes: secondBytes,
  );
  final downloadedSecond = await api.downloadRevision(
    deviceToken: first.deviceToken,
    revision: secondHead.revision,
  );
  final openedSecond = await crypto.decryptVault(
    bytes: downloadedSecond.bytes,
    accountId: first.accountId,
    expectedRevision: secondHead.revision,
    keyMaterial: bundle.keyMaterial,
  );
  _expectTitles(openedSecond, const ['Windows item', 'Android item']);

  final newPassword = '$password-new';
  final rotated = await crypto.rewrapKeyEnvelope(
    keyMaterial: bundle.keyMaterial,
    newPassword: newPassword,
    envelopeRevision: 2,
    kdfOverride: kdf,
  );
  await api.rotateKeyEnvelope(
    deviceToken: first.deviceToken,
    expectedEnvelopeRevision: 1,
    rotationVerifier: await crypto.rotationVerifierForKeyMaterial(
      bundle.keyMaterial,
    ),
    keyEnvelope: rotated.envelope,
  );
  final rotatedEnvelope = await api.getKeyEnvelope(second.deviceToken);
  if (rotatedEnvelope.envelopeRevision != 2) {
    throw const RemoteSyncException('Key envelope revision did not rotate.');
  }
  final rotatedKey = await crypto.openKeyEnvelope(
    envelope: rotatedEnvelope,
    password: newPassword,
  );
  _expectSameKey(rotatedKey.syncDek, bundle.keyMaterial.syncDek);

  final devices = await api.listDevices(first.deviceToken);
  if (devices.length != 2) {
    throw const RemoteSyncException('Expected two active devices.');
  }
  await api.revokeDevice(
    deviceToken: first.deviceToken,
    deviceId: second.device.id,
  );
  try {
    await api.getHead(second.deviceToken);
    throw const RemoteSyncException('Revoked device was still authorized.');
  } on RemoteSyncHttpException catch (error) {
    if (error.statusCode != 401) {
      rethrow;
    }
  }
}

VaultData _vaultWithTitles(List<String> titles) {
  final timestamp = DateTime.utc(2026, 11, 16);
  return VaultData(
    items: [
      for (final title in titles)
        VaultItem(
          id: 'item-${title.toLowerCase().replaceAll(' ', '-')}',
          title: title,
          username: 'user@example.com',
          password: 'secret-$title',
          url: 'https://example.com',
          notes: '',
          tags: const ['smoke'],
          createdAt: timestamp,
          updatedAt: timestamp,
        ),
    ],
    updatedAt: timestamp,
  );
}

void _expectSameKey(Uint8List left, Uint8List right) {
  if (left.length != right.length || !_sameBytes(left, right)) {
    throw const RemoteSyncException('Remote sync key material mismatch.');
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

void _expectTitles(VaultData vault, List<String> expectedTitles) {
  final actualTitles = vault.activeItems.map((item) => item.title).toSet();
  if (actualTitles.length != expectedTitles.length ||
      !actualTitles.containsAll(expectedTitles)) {
    throw RemoteSyncException(
      'Unexpected vault titles: ${actualTitles.join(', ')}',
    );
  }
}
