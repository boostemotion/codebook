import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:cipherbook/models/vps_update_models.dart';
import 'package:cipherbook/services/vps_release_service.dart';

void main() {
  test('selects the highest stable VPS release and ignores drafts', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      expect(request.uri.queryParameters['per_page'], '50');
      expect(request.headers.value('user-agent'), 'Cipherbook-VPS-Updater/1');
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode([
            _release('v1.6.7'),
            _release('vps-v0.2.0'),
            _release('vps-v0.10.0'),
            _release('vps-v9.0.0', draft: true),
            _release('vps-v1.0.0', prerelease: true),
            _release('vps-v2.0.0-beta.1'),
          ]),
        );
      await request.response.close();
    });

    final service = VpsReleaseService(
      releasesUri: Uri.parse(
        'http://127.0.0.1:${server.port}/repos/boostemotion/codebook/releases'
        '?per_page=50',
      ),
    );
    final release = await service.latestStableRelease();

    expect(release, isNotNull);
    expect(release!.tagName, 'vps-v0.10.0');
    expect(release.version, '0.10.0');
    expect(release.pageUrl, contains('/releases/tag/vps-v0.10.0'));
  });

  test('returns null when no VPS release is published', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode([_release('v1.6.7')]));
      await request.response.close();
    });

    final service = VpsReleaseService(
      releasesUri: Uri.parse(
        'http://127.0.0.1:${server.port}/repos/boostemotion/codebook/releases',
      ),
    );

    expect(await service.latestStableRelease(), isNull);
  });

  test('compares semantic versions numerically', () {
    expect(compareSemanticVersions('0.10.0', '0.9.9'), 1);
    expect(compareSemanticVersions('v1.2.3', '1.2.3'), 0);
    expect(compareSemanticVersions('1.2.3+build', '1.2.4'), -1);
    expect(compareSemanticVersions('not-a-version', '1.2.3'), isNull);
  });
}

Map<String, dynamic> _release(
  String tagName, {
  bool draft = false,
  bool prerelease = false,
}) => {
  'tag_name': tagName,
  'draft': draft,
  'prerelease': prerelease,
  'html_url': 'https://github.com/boostemotion/codebook/releases/tag/$tagName',
  'published_at': '2026-11-29T08:00:00Z',
};
