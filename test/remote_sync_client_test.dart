import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cipherbook/models/remote_sync_models.dart';
import 'package:cipherbook/models/vault_models.dart';
import 'package:cipherbook/services/remote_sync_client.dart';

void main() {
  test('implements bootstrap, head, upload and download over HTTP', () async {
    const deviceToken =
        'cbdev_client_test_token_0123456789abcdef0123456789abcdef';
    const bootstrapToken = 'bootstrap-token-for-client-test';
    var head = RemoteSyncHead.empty;
    var envelope = _testEnvelope();
    Uint8List? revisionBytes;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      try {
        if (request.uri.path == '/v1/server-info') {
          await _json(request, HttpStatus.ok, {
            'name': 'cipherbookd',
            'version': 'test',
            'protocolVersion': remoteSyncProtocolVersion,
            'maxBlobBytes': remoteSyncMaxDocumentBytes,
          });
          return;
        }
        if (request.uri.path == '/v1/account/bootstrap') {
          expect(
            request.headers.value('x-cipherbook-bootstrap-token'),
            bootstrapToken,
          );
          final body =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, dynamic>;
          expect(body['deviceName'], 'Windows');
          expect(
            base64Decode(body['keyRotationVerifier'] as String),
            hasLength(32),
          );
          await _json(request, HttpStatus.created, {
            'account': {
              'id': 'acct_client_test',
              'displayName': body['displayName'],
              'createdAt': '2026-11-16T04:00:00Z',
            },
            'device': _deviceJson('dev_client_test', 'Windows'),
            'deviceToken': deviceToken,
          });
          return;
        }
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer $deviceToken',
        );
        if (request.uri.path == '/v1/devices/current' &&
            request.method == 'PATCH') {
          final body =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, dynamic>;
          expect(body['deviceName'], 'Studio Workstation');
          await _json(
            request,
            HttpStatus.ok,
            _deviceJson('dev_client_test', 'Studio Workstation'),
          );
          return;
        }
        if (request.uri.path == '/v1/account/key-envelope') {
          if (request.method == 'PUT') {
            final body =
                jsonDecode(await utf8.decoder.bind(request).join())
                    as Map<String, dynamic>;
            expect(body['expectedEnvelopeRevision'], 1);
            expect(
              base64Decode(body['keyRotationVerifier'] as String),
              hasLength(32),
            );
            envelope = RemoteSyncKeyEnvelope.fromApiJson(
              body['keyEnvelope'] as Map<String, dynamic>,
            );
          }
          await _json(request, HttpStatus.ok, envelope.toApiJson());
          return;
        }
        if (request.uri.path == '/v1/vault/head' && request.method == 'GET') {
          await _json(request, HttpStatus.ok, head.toJson());
          return;
        }
        if (request.uri.path == '/v1/vault/revisions/1' &&
            request.method == 'PUT') {
          expect(request.headers.value('x-cipherbook-base-revision'), '0');
          expect(request.headers.value('x-cipherbook-parent-hash'), '');
          expect(request.headers.value('idempotency-key'), 'test-upload-key');
          revisionBytes = await _readBytes(request);
          final hash = await _hashHex(revisionBytes!);
          expect(request.headers.value('x-cipherbook-content-sha256'), hash);
          head = RemoteSyncHead(revision: 1, hash: hash);
          await _json(request, HttpStatus.created, head.toJson());
          return;
        }
        if (request.uri.path == '/v1/vault/revisions/1' &&
            request.method == 'GET') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.binary
            ..headers.set('x-cipherbook-revision', '1')
            ..headers.set(
              'x-cipherbook-blob-hash',
              await _hashHex(revisionBytes!),
            )
            ..headers.set('x-cipherbook-parent-hash', '')
            ..add(revisionBytes!);
          await request.response.close();
          return;
        }
        if (request.uri.path == '/v1/vault/revisions/2' &&
            request.method == 'PUT') {
          await request.drain<void>();
          await _json(request, HttpStatus.conflict, {
            'code': 'revision_conflict',
            'message': 'vault head changed',
            'head': head.toJson(),
          });
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      } catch (error) {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.write('$error');
        await request.response.close();
      }
    });
    final client = RemoteSyncClient(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
    );

    final info = await client.getServerInfo();
    expect(info.protocolVersion, remoteSyncProtocolVersion);
    final bootstrap = await client.bootstrap(
      bootstrapToken: bootstrapToken,
      displayName: 'Test Vault',
      deviceName: 'Windows',
      keyEnvelope: _testEnvelope(),
      rotationVerifier: Uint8List(32),
    );
    expect(bootstrap.accountId, 'acct_client_test');
    expect(bootstrap.deviceToken, deviceToken);
    final renamed = await client.updateCurrentDeviceName(
      deviceToken: deviceToken,
      deviceName: 'Studio Workstation',
    );
    expect(renamed.name, 'Studio Workstation');
    expect((await client.getKeyEnvelope(deviceToken)).keyGeneration, 1);
    final rotatedEnvelope = RemoteSyncKeyEnvelope(
      kdf: _testEnvelope().kdf,
      wrappedSyncDek: Uint8List.fromList(const [9, 8, 7]),
      keyGeneration: 1,
      envelopeRevision: 2,
    );
    expect(
      (await client.rotateKeyEnvelope(
        deviceToken: deviceToken,
        expectedEnvelopeRevision: 1,
        rotationVerifier: Uint8List(32),
        keyEnvelope: rotatedEnvelope,
      )).envelopeRevision,
      2,
    );
    expect((await client.getHead(deviceToken)).revision, 0);

    final uploadBytes = Uint8List.fromList(utf8.encode('encrypted revision'));
    final uploaded = await client.uploadRevision(
      deviceToken: deviceToken,
      revision: 1,
      baseRevision: 0,
      parentHash: '',
      bytes: uploadBytes,
      idempotencyKey: 'test-upload-key',
    );
    expect(uploaded.revision, 1);

    final downloaded = await client.downloadRevision(
      deviceToken: deviceToken,
      revision: 1,
    );
    expect(downloaded.bytes, uploadBytes);
    expect(downloaded.hash, uploaded.hash);

    await expectLater(
      client.uploadRevision(
        deviceToken: deviceToken,
        revision: 2,
        baseRevision: 1,
        parentHash: uploaded.hash,
        bytes: Uint8List.fromList(const [1, 2, 3]),
      ),
      throwsA(
        isA<RemoteSyncConflictException>().having(
          (error) => error.head.revision,
          'head revision',
          1,
        ),
      ),
    );
  });

  test('rejects cleartext non-loopback server URLs', () {
    expect(
      () => RemoteSyncClient(baseUri: Uri.parse('http://example.com')),
      throwsA(isA<FormatException>()),
    );
  });
}

RemoteSyncKeyEnvelope _testEnvelope() => RemoteSyncKeyEnvelope(
  kdf: KdfConfig(
    memoryKiB: minVaultKdfMemoryKiB,
    iterations: 1,
    parallelism: 1,
    salt: Uint8List(vaultKdfSaltLength),
  ),
  wrappedSyncDek: Uint8List.fromList(const [1, 2, 3, 4]),
  keyGeneration: 1,
);

Map<String, dynamic> _deviceJson(String id, String name) => {
  'id': id,
  'name': name,
  'status': 'active',
  'createdAt': '2026-11-16T04:00:00Z',
  'lastSeenAt': '2026-11-16T04:00:00Z',
};

Future<void> _json(
  HttpRequest request,
  int status,
  Map<String, dynamic> value,
) async {
  request.response
    ..statusCode = status
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(value));
  await request.response.close();
}

Future<Uint8List> _readBytes(HttpRequest request) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in request) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}

Future<String> _hashHex(List<int> bytes) async {
  final hash = await Sha256().hash(bytes);
  return hash.bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
}
