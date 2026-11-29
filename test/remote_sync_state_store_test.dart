import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:cipherbook/models/remote_sync_models.dart';
import 'package:cipherbook/models/vault_models.dart';
import 'package:cipherbook/services/remote_sync_state_store.dart';

void main() {
  test(
    'stores the device token encrypted and restores sync progress',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cipherbook-remote-state-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final store = FileRemoteSyncStateStore(directory: directory);
      final wrappingKey = Uint8List.fromList(
        List<int>.generate(32, (index) => index + 1),
      );
      const deviceToken =
          'cbdev_state_test_token_0123456789abcdef0123456789abcdef';
      final account = RemoteSyncAccount(
        baseUri: Uri.parse('https://sync.example.com'),
        accountId: 'acct_state_test',
        deviceId: 'dev_state_test',
        deviceName: 'Windows',
        deviceToken: deviceToken,
        keyEnvelope: RemoteSyncKeyEnvelope(
          kdf: KdfConfig(
            memoryKiB: minVaultKdfMemoryKiB,
            iterations: 1,
            parallelism: 1,
            salt: Uint8List(vaultKdfSaltLength),
          ),
          wrappedSyncDek: Uint8List.fromList(const [1, 2, 3, 4]),
          keyGeneration: 1,
        ),
        progress: RemoteSyncProgress(
          revision: 7,
          hash: List.filled(64, 'a').join(),
          lastSyncedAt: DateTime.utc(2026, 11, 16, 4, 5),
        ),
        localKeyCache: RemoteSyncLocalKeyCache(
          keyGeneration: 1,
          wrappedSyncDek: CipherPayload(
            nonce: Uint8List(xchacha20NonceLength),
            cipherText: Uint8List.fromList(const [1, 2, 3, 4]),
            mac: Uint8List(poly1305MacLength),
          ),
        ),
        autoSyncEnabled: true,
      );

      await store.save(account, wrappingKey);
      final raw = await File(
        '${directory.path}${Platform.pathSeparator}remote-sync-state.json',
      ).readAsString();
      expect(raw, isNot(contains(deviceToken)));

      final restored = await store.load(wrappingKey);
      expect(restored, isNotNull);
      expect(restored!.accountId, account.accountId);
      expect(restored.deviceToken, deviceToken);
      expect(restored.progress.revision, 7);
      expect(restored.progress.hash, account.progress.hash);
      expect(restored.localKeyCache, isNotNull);
      expect(restored.localKeyCache!.keyGeneration, 1);
      expect(restored.autoSyncEnabled, isTrue);

      final wrongKey = Uint8List(32);
      await expectLater(
        store.load(wrongKey),
        throwsA(isA<RemoteSyncStateException>()),
      );
    },
  );

  test('returns null when no remote account is configured', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cipherbook-remote-empty-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final store = FileRemoteSyncStateStore(directory: directory);

    expect(await store.load(Uint8List(32)), isNull);
  });
}
