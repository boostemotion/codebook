import 'dart:io';

import 'package:cipherbook/services/app_release_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('selects the highest stable application release', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      expect(request.headers.value('user-agent'), 'Cipherbook-Updater');
      expect(
        request.headers.value(HttpHeaders.acceptHeader),
        contains('application/atom+xml'),
      );
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType('application', 'atom+xml')
        ..write(
          _feed([
            _entry('v1.6.12', title: 'Cipherbook 1.6.12'),
            _entry('vps-v9.0.0', title: 'VPS only'),
            _entry('v1.7.0', title: 'Cipherbook &amp; Update'),
            _entry('v2.0.0-beta.1', title: 'Preview'),
          ]),
        );
      await request.response.close();
    });

    final service = AppReleaseService(
      releaseFeedUri: Uri.parse(
        'http://127.0.0.1:${server.port}/releases.atom',
      ),
    );
    final release = await service.latestStableRelease();

    expect(release, isNotNull);
    expect(release!.tagName, 'v1.7.0');
    expect(release.version, '1.7.0');
    expect(release.title, 'Cipherbook & Update');
    expect(release.pageUrl, endsWith('/releases/tag/v1.7.0'));
  });

  test('returns null when GitHub has no application release', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType('application', 'atom+xml')
        ..write(_feed([_entry('vps-v0.2.0')]));
      await request.response.close();
    });

    final service = AppReleaseService(
      releaseFeedUri: Uri.parse(
        'http://127.0.0.1:${server.port}/releases.atom',
      ),
    );

    expect(await service.latestStableRelease(), isNull);
  });
}

String _feed(List<String> entries) =>
    '''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Release notes from codebook</title>
  ${entries.join('\n')}
</feed>''';

String _entry(String tagName, {String? title}) {
  final pageUrl =
      'https://github.com/boostemotion/codebook/releases/tag/$tagName';
  return '''<entry>
  <id>tag:github.com,2008:Repository/1/$tagName</id>
  <updated>2026-11-29T08:00:00Z</updated>
  <link rel="alternate" type="text/html" href="$pageUrl"/>
  <title>${title ?? tagName}</title>
</entry>''';
}
