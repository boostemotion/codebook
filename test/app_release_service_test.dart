import 'dart:convert';
import 'dart:io';

import 'package:cipherbook/services/app_release_service.dart';
import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('plain v tags', () {
    test('accepted on every platform with a matching asset', () async {
      final server = await _serveReleases([
        _release(
          'v1.7.0',
          assets: [
            'Cipherbook-1.7.0-android.apk',
            'Cipherbook-1.7.0-windows-setup.exe',
            'Cipherbook-1.7.0-ios-unsigned.ipa',
          ],
        ),
        _release('v1.6.12', assets: ['Cipherbook-1.6.12-android.apk']),
      ]);
      addTearDown(() => server.close(force: true));
      final service = _service(server);

      for (final platform in [
        TargetPlatform.android,
        TargetPlatform.windows,
        TargetPlatform.iOS,
      ]) {
        final release = await service.latestStableRelease(platform: platform);
        expect(release?.tagName, 'v1.7.0', reason: '$platform');
        expect(release?.version, '1.7.0', reason: '$platform');
      }

      final android = await service.latestStableRelease(
        platform: TargetPlatform.android,
      );
      expect(android!.assetName, 'Cipherbook-1.7.0-android.apk');
      expect(android.assetUrl, contains('Cipherbook-1.7.0-android.apk'));
      expect(android.pageUrl, endsWith('/releases/tag/v1.7.0'));
    });
  });

  group('platform-prefixed tags', () {
    test('accepted only by the matching platform', () async {
      final server = await _serveReleases([
        _release('ios-v2.0.0', assets: ['Cipherbook-2.0.0-ios-unsigned.ipa']),
        _release('android-v2.1.0', assets: ['Cipherbook-2.1.0-android.apk']),
        _release(
          'windows-v1.9.0',
          assets: ['Cipherbook-1.9.0-windows-setup.exe'],
        ),
      ]);
      addTearDown(() => server.close(force: true));
      final service = _service(server);

      expect(
        (await service.latestStableRelease(
          platform: TargetPlatform.iOS,
        ))?.tagName,
        'ios-v2.0.0',
      );
      expect(
        (await service.latestStableRelease(
          platform: TargetPlatform.android,
        ))?.tagName,
        'android-v2.1.0',
      );
      expect(
        (await service.latestStableRelease(
          platform: TargetPlatform.windows,
        ))?.tagName,
        'windows-v1.9.0',
      );

      final ios = await service.latestStableRelease(
        platform: TargetPlatform.iOS,
      );
      expect(ios!.assetName, 'Cipherbook-2.0.0-ios-unsigned.ipa');
    });
  });

  group('ignored releases', () {
    test(
      'vps, extension, draft, prerelease and suffixed tags are skipped',
      () async {
        final server = await _serveReleases([
          _release('vps-v9.9.9', assets: ['cipherbookd-linux-amd64']),
          _release('ext-v9.9.9', assets: ['cipherbook-extension.zip']),
          _release(
            'v5.0.0',
            draft: true,
            assets: ['Cipherbook-5.0.0-ios-unsigned.ipa'],
          ),
          _release(
            'ios-v6.0.0',
            prerelease: true,
            assets: ['Cipherbook-6.0.0-ios-unsigned.ipa'],
          ),
          _release(
            'v3.0.0-beta.1',
            assets: ['Cipherbook-3.0.0-ios-unsigned.ipa'],
          ),
          _release(
            'ios-v4.0.0-phase1',
            assets: ['Cipherbook-4.0.0-ios-unsigned.ipa'],
          ),
          _release(
            'android-v4.0.0-beta.2',
            assets: ['Cipherbook-4.0.0-android.apk'],
          ),
          _release('v1.0.0', assets: ['Cipherbook-1.0.0-ios-unsigned.ipa']),
        ]);
        addTearDown(() => server.close(force: true));
        final service = _service(server);

        final ios = await service.latestStableRelease(
          platform: TargetPlatform.iOS,
        );
        expect(ios?.tagName, 'v1.0.0');
      },
    );

    test('returns null when only ineligible releases exist', () async {
      final server = await _serveReleases([
        _release('vps-v0.2.0', assets: ['cipherbookd-linux-amd64']),
        _release(
          'windows-v1.0.0',
          assets: ['Cipherbook-1.0.0-windows-setup.exe'],
        ),
      ]);
      addTearDown(() => server.close(force: true));
      final service = _service(server);

      expect(
        await service.latestStableRelease(platform: TargetPlatform.android),
        isNull,
      );
    });
  });

  group('asset requirement', () {
    test(
      'higher plain release without the platform asset does not win',
      () async {
        final server = await _serveReleases([
          _release('v2.0.0', assets: ['Cipherbook-2.0.0-windows-setup.exe']),
          _release(
            'v1.5.0',
            assets: [
              'Cipherbook-1.5.0-android.apk',
              'Cipherbook-1.5.0-windows-setup.exe',
              'Cipherbook-1.5.0-ios-unsigned.ipa',
            ],
          ),
        ]);
        addTearDown(() => server.close(force: true));
        final service = _service(server);

        expect(
          (await service.latestStableRelease(
            platform: TargetPlatform.android,
          ))?.tagName,
          'v1.5.0',
        );
        expect(
          (await service.latestStableRelease(
            platform: TargetPlatform.iOS,
          ))?.tagName,
          'v1.5.0',
        );
        expect(
          (await service.latestStableRelease(
            platform: TargetPlatform.windows,
          ))?.tagName,
          'v2.0.0',
        );
      },
    );
  });
}

AppReleaseService _service(HttpServer server) {
  return AppReleaseService(
    releasesUri: Uri.parse('http://127.0.0.1:${server.port}/releases'),
  );
}

Future<HttpServer> _serveReleases(List<Map<String, Object?>> releases) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    expect(request.headers.value('user-agent'), 'Cipherbook-Updater');
    expect(
      request.headers.value(HttpHeaders.acceptHeader),
      contains('application/vnd.github+json'),
    );
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType('application', 'json')
      ..write(jsonEncode(releases));
    await request.response.close();
  });
  return server;
}

Map<String, Object?> _release(
  String tagName, {
  bool draft = false,
  bool prerelease = false,
  List<String> assets = const [],
}) {
  return {
    'tag_name': tagName,
    'name': 'Cipherbook $tagName',
    'draft': draft,
    'prerelease': prerelease,
    'html_url':
        'https://github.com/boostemotion/codebook/releases/tag/$tagName',
    'published_at': '2026-11-29T08:00:00Z',
    'assets': [
      for (final name in assets)
        {
          'name': name,
          'browser_download_url':
              'https://github.com/boostemotion/codebook/releases/download/$tagName/$name',
        },
    ],
  };
}
