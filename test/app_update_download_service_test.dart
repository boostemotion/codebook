import 'dart:async';
import 'dart:io';

import 'package:cipherbook/models/app_update_models.dart';
import 'package:cipherbook/services/app_update_download_service.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

const _assetName = 'Cipherbook-1.0.0-android.apk';
final _assetBytes = List<int>.generate(8192, (i) => i % 251);

void main() {
  late Directory tempDir;
  late HttpServer server;
  var assetHits = 0;
  Completer<void>? assetGate;

  Future<String> sha256Hex(List<int> bytes) async {
    final digest = await Sha256().hash(bytes);
    return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  String assetUrl() =>
      'http://127.0.0.1:${server.port}/boostemotion/codebook/releases/download/v1.0.0/$_assetName';

  String manifestUrl() =>
      'http://127.0.0.1:${server.port}/boostemotion/codebook/releases/download/v1.0.0/SHA256SUMS';

  AppUpdateDownloadService service() {
    return AppUpdateDownloadService(
      directoryProvider: () async => tempDir,
      allowedDownloadHosts: {'127.0.0.1'},
    );
  }

  AppReleaseInfo release({String? digest, String? viaManifest}) {
    return AppReleaseInfo(
      tagName: 'v1.0.0',
      version: '1.0.0',
      pageUrl: 'https://github.com/boostemotion/codebook/releases/tag/v1.0.0',
      assetName: _assetName,
      assetUrl: assetUrl(),
      assetDigest: digest,
      checksumManifestUrl: viaManifest,
    );
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cipherbook_update_test');
    assetHits = 0;
    assetGate = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path.endsWith('SHA256SUMS')) {
        final hex = await sha256Hex(_assetBytes);
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.text
          ..write('$hex  $_assetName\n');
      } else {
        assetHits++;
        request.response.headers.contentLength = _assetBytes.length;
        request.response.add(_assetBytes);
        final gate = assetGate;
        if (gate != null) {
          await gate.future;
        }
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('downloads and verifies against the asset digest', () async {
    final file = await service().downloadVerifiedUpdate(
      release(digest: await sha256Hex(_assetBytes)),
    );

    expect(await file.readAsBytes(), _assetBytes);
    expect(file.path, endsWith(_assetName));
    expect(await File('${file.path}.part').exists(), isFalse);
  });

  test('checksum mismatch deletes the file and fails closed', () async {
    await expectLater(
      service().downloadVerifiedUpdate(release(digest: '0' * 64)),
      throwsA(
        isA<AppUpdateDownloadException>().having(
          (e) => e.message,
          'message',
          contains('校验失败'),
        ),
      ),
    );

    final updates = Directory('${tempDir.path}/updates');
    expect(await updates.exists(), isTrue);
    expect(await updates.list().toList(), isEmpty);
  });

  test('no digest and no manifest refuses before downloading', () async {
    await expectLater(
      service().downloadVerifiedUpdate(release()),
      throwsA(
        isA<AppUpdateDownloadException>().having(
          (e) => e.message,
          'message',
          contains('缺少可验证的校验信息'),
        ),
      ),
    );
    expect(assetHits, 0);
  });

  test('resolves the digest from the SHA256SUMS manifest', () async {
    final file = await service().downloadVerifiedUpdate(
      release(viaManifest: manifestUrl()),
    );
    expect(await file.readAsBytes(), _assetBytes);
  });

  test('arbitrary download hosts are rejected', () async {
    final evil = AppReleaseInfo(
      tagName: 'v1.0.0',
      version: '1.0.0',
      pageUrl: 'https://github.com/boostemotion/codebook/releases/tag/v1.0.0',
      assetName: _assetName,
      assetUrl:
          'https://evil.example.com/boostemotion/codebook/releases/download/v1.0.0/$_assetName',
      assetDigest: '0' * 64,
    );

    await expectLater(
      service().downloadVerifiedUpdate(evil),
      throwsA(
        isA<AppUpdateDownloadException>().having(
          (e) => e.message,
          'message',
          contains('下载地址无效'),
        ),
      ),
    );
    expect(assetHits, 0);
  });

  test('cancellation removes the partial file', () async {
    final token = AppUpdateCancellationToken();
    await expectLater(
      service().downloadVerifiedUpdate(
        release(digest: await sha256Hex(_assetBytes)),
        cancellationToken: token,
        onProgress: (received, total) {
          if (received > 0) {
            token.cancel();
          }
        },
      ),
      throwsA(isA<AppUpdateDownloadCancelled>()),
    );

    final updates = Directory('${tempDir.path}/updates');
    final leftovers = await updates.list().toList();
    expect(leftovers, isEmpty, reason: 'no partial or final file may remain');
  });

  test('a concurrent download is refused', () async {
    final gate = Completer<void>();
    assetGate = gate;
    final downloader = service();

    final first = downloader.downloadVerifiedUpdate(
      release(digest: await sha256Hex(_assetBytes)),
    );
    await expectLater(
      downloader.downloadVerifiedUpdate(
        release(digest: await sha256Hex(_assetBytes)),
      ),
      throwsStateError,
    );

    gate.complete();
    final file = await first;
    expect(await file.exists(), isTrue);
  });

  test('missing asset URL is an explicit no-download state', () async {
    const noAsset = AppReleaseInfo(
      tagName: 'v1.0.0',
      version: '1.0.0',
      pageUrl: 'https://github.com/boostemotion/codebook/releases/tag/v1.0.0',
    );
    await expectLater(
      service().downloadVerifiedUpdate(noAsset),
      throwsA(isA<AppUpdateDownloadException>()),
    );
    expect(assetHits, 0);
  });
}
